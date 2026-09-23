import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../../../core/services/auth_service.dart';
import '../../../../core/services/cycle_service.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/services/user_service.dart';
import '../../../../core/utils/helpers.dart';
import '../../data/models/cycle_types.dart';
import '../../data/models/period_record.dart';
import '../../domain/cycle_calculator.dart';

/// App-wide ChangeNotifier that holds the authoritative [CycleStatus].
///
/// Listens to:
/// 1. Auth state changes
/// 2. User profile (for setupFlow / cycle settings)
/// 3. Cycle logs (for isPeriodStart flags on daily log docs)
/// 4. Periods subcollection (for confirmed period records)
///
/// All screens consume this via CycleProvider.of(context).
/// The UI never does cycle math — it reads from [currentStatus].
class CycleStateNotifier extends ChangeNotifier {
  // ── State ─────────────────────────────────────────────────────────────────

  CycleStatus _currentStatus = CycleStatus.empty;
  CycleSettings _settings = CycleSettings.defaults;
  bool _isLoading = true;
  String? _error;

  CycleStatus get currentStatus => _currentStatus;
  CycleSettings get settings => _settings;
  bool get isLoading => _isLoading;
  String? get error => _error;

  /// True ONLY when the user has an actively confirmed, running period.
  ///
  /// Client-correct rules (Clue-style). Period is active when ALL hold:
  ///   1. At least one confirmed period start exists (PeriodRecord subcollection
  ///      OR a cycle_log with isPeriodStart == true).
  ///   2. Today is within 17 days of the cycle anchor (physiological max + 3-day
  ///      buffer; menorrhagia can last up to 14 days).
  ///   3. No explicit [isPeriodEnd] log found in the active window.
  ///   4. No [PeriodRecord.endDate] exists in Firestore for this cycle start.
  ///   5. At least one of the following is true:
  ///      a) Today IS the anchor date (Day 1 — always show active immediately)
  ///      b) ANY bleeding has ever been logged since the anchor date up to today
  ///
  /// ⚠️ IMPORTANT: The period is NOT auto-ended by the passage of time alone.
  /// The user must explicitly stop it (Stop Period button or "Period ended today"
  /// toggle). This matches the client requirement: "the 5th month it could be
  /// 10 days — there's no way to track that."
  ///
  /// This is the single gating condition for the "Active Period / Stop Period"
  /// banner. Purely algorithmic phase predictions NEVER trigger this getter.
  bool get hasActivePeriod {
    // Condition 1: must have a confirmed period start
    final confirmedStarts = _getConfirmedStartDates();
    if (confirmedStarts.isEmpty) return false;

    final DateTime today = DateTime.now();
    final DateTime todayNorm = DateTime(today.year, today.month, today.day);

    final DateTime anchor = DateTime(
      _currentStatus.periodStartDate.year,
      _currentStatus.periodStartDate.month,
      _currentStatus.periodStartDate.day,
    );

    // Condition 2: Today must be on or after the anchor, within 17-day window.
    // 17 = physiological max (14 days menorrhagia) + 3-day grace buffer.
    final int daysSinceStart = todayNorm.difference(anchor).inDays;
    if (daysSinceStart < 0 || daysSinceStart > 17) return false;

    // Condition 3: Check for explicit isPeriodEnd log within this cycle window
    for (final entry in _allLogs.entries) {
      final date = DateTime.tryParse(entry.key);
      if (date == null) continue;
      final dateNorm = DateTime(date.year, date.month, date.day);
      if (!dateNorm.isBefore(anchor) &&
          !dateNorm.isAfter(todayNorm) &&
          entry.value.isPeriodEnd) {
        return false; // User explicitly ended this period via log sheet
      }
    }

    // Condition 4: Check for PeriodRecord.endDate in Firestore
    if (_periodEndForStart(anchor) != null) return false;

    // Condition 5a: Day 1 — always show Active Period banner immediately
    // (user just started their period; no bleeding log yet is fine)
    if (daysSinceStart == 0) return true;

    // Condition 5b: Any bleeding logged since the anchor = period is ongoing.
    // The period stays active as long as the user ever logged bleeding in this
    // cycle window. The user must explicitly stop it — we do NOT auto-end it.
    for (final entry in _allLogs.entries) {
      final date = DateTime.tryParse(entry.key);
      if (date == null) continue;
      final dateNorm = DateTime(date.year, date.month, date.day);
      if (!dateNorm.isBefore(anchor) && !dateNorm.isAfter(todayNorm)) {
        if (entry.value.isBleeding || entry.value.isPeriodStart) {
          return true; // Confirmed bleeding found in this cycle window
        }
      }
    }

    // No bleeding ever logged and not day 1 — period not confirmed active yet.
    // (Edge case: user hit "Start Period" but never logged any actual flow.
    //  Show banner for the first 3 days then stop — prevents phantom periods.)
    return daysSinceStart <= 2;
  }

  // ── Subscriptions ─────────────────────────────────────────────────────────

  StreamSubscription<dynamic>? _authSub;
  StreamSubscription<dynamic>? _profileSub;
  StreamSubscription<Map<String, DayJournal>>? _logsSub;
  StreamSubscription<List<PeriodRecord>>? _periodsSub;

  // Raw data from subscriptions
  Map<String, DayJournal> _allLogs = {};
  List<PeriodRecord> _periodRecords = [];

  // ── Constructor ───────────────────────────────────────────────────────────

  CycleStateNotifier() {
    _initAuthListener();
  }

  // ── Initialisation ────────────────────────────────────────────────────────

  void _initAuthListener() {
    _authSub = AuthService.instance.authStateChanges.listen((user) {
      if (user == null) {
        _cancelDataSubscriptions();
        _currentStatus = CycleStatus.empty;
        _settings = CycleSettings.defaults;
        _isLoading = false;
        _error = null;
        notifyListeners();
      } else {
        _subscribeToUserData(user.uid);
      }
    });
  }

  void _subscribeToUserData(String uid) {
    _cancelDataSubscriptions();
    _isLoading = true;
    notifyListeners();

    // 1. Profile stream (cycle settings live here in setupFlow map or top-level user doc)
    _profileSub = UserService.instance
        .getUserProfileStream(uid)
        .listen(
          (docSnap) {
            final data = docSnap.data();
            if (data != null) {
              if (data['setupFlow'] is Map) {
                final setupMap = Map<String, dynamic>.from(
                  data['setupFlow'] as Map,
                );
                _settings = CycleSettings.fromSetupFlowMap(setupMap);
              } else if (data['cycleLength'] != null ||
                  data['lastPeriodStart'] != null ||
                  data['periodLength'] != null) {
                _settings = CycleSettings.fromSetupFlowMap(
                  Map<String, dynamic>.from(data),
                );
              }
              _recompute();
            }
          },
          onError: (e) {
            Helpers.log('CycleStateNotifier profile stream error: $e');
            _error = 'Failed to load cycle settings';
            _isLoading = false;
            notifyListeners();
          },
        );

    // 2. All cycle logs (full stream — needed for cross-month anchor detection)
    _logsSub = CycleService.instance
        .streamCycleLogs(uid)
        .listen(
          (logsMap) {
            _allLogs = logsMap;
            // Fix #2+5: Self-healing cleanup — if any PeriodRecord exists in Firestore
            // but its corresponding cycle_log has isPeriodStart=false (user deselected it),
            // proactively delete the stale PeriodRecord. This handles legacy data and
            // any edge cases where the delete-on-unselect previously failed silently.
            _cleanupStalePeriodRecords(uid, logsMap);
            _recompute();
          },
          onError: (e) {
            Helpers.log('CycleStateNotifier logs stream error: $e');
          },
        );

    // 3. Confirmed period records subcollection
    _periodsSub = CycleService.instance
        .streamPeriodRecords(uid)
        .listen(
          (records) {
            _periodRecords = records;
            _recompute();
          },
          onError: (e) {
            Helpers.log('CycleStateNotifier periods stream error: $e');
          },
        );
  }

  // ── Core Computation ──────────────────────────────────────────────────────

  void _recompute() {
    final DateTime today = DateTime.now();

    // Collect all confirmed period start dates (from subcollection & logs)
    final List<DateTime> confirmedStarts = _getConfirmedStartDates(today);

    // Find the most recent confirmed period anchor
    final DateTime? confirmedAnchor = confirmedStarts.isNotEmpty
        ? confirmedStarts.first
        : null;

    // Only apply adaptive rolling averages if user has sufficient history (2+ completed cycles)
    final bool hasSufficientHistory = confirmedStarts.length >= 2;

    final int effectiveCycleLength = hasSufficientHistory
        ? CycleCalculator.computeAdaptiveCycleLength(
            confirmedStarts: confirmedStarts,
            fallbackLength: _settings.cycleLength,
          )
        : _settings.cycleLength;

    final int effectivePeriodLength = hasSufficientHistory
        ? CycleCalculator.computeAdaptivePeriodLength(
            confirmedStarts: confirmedStarts,
            allLogs: _allLogs,
            fallbackLength: _settings.periodLength,
            cycleLength: effectiveCycleLength,
          )
        : _settings.periodLength;

    final updatedSettings = _settings.copyWith(
      cycleLength: effectiveCycleLength,
      periodLength: effectivePeriodLength,
    );

    final CycleStatistics stats = CycleCalculator.computeStatistics(
      confirmedStarts: confirmedStarts,
      fallbackLength: _settings.cycleLength,
    );

    try {
      _currentStatus = CycleCalculator.compute(
        settings: updatedSettings,
        today: today,
        confirmedPeriodStart: confirmedAnchor,
        allLogs: _allLogs,
        stats: stats,
      );
      _isLoading = false;
      _error = null;
      _checkAndTriggerNotifications(_currentStatus.predictions);
    } catch (e) {
      Helpers.log('CycleStateNotifier compute error: $e');
      _error = 'Cycle calculation failed';
      _isLoading = false;
    }

    notifyListeners();
  }

  void _checkAndTriggerNotifications(CyclePredictions predictions) {
    try {
      final daysToPeriod = predictions.daysUntilNextPeriod;
      if (daysToPeriod == 2) {
        NotificationService.instance.showNotification(
          id: 101,
          title: 'Period Reminder 🌸',
          body:
              'Your next period is predicted to start in 2 days. Take time to rest and prepare!',
        );
      } else if (daysToPeriod == 0) {
        NotificationService.instance.showNotification(
          id: 102,
          title: 'Cycle Update 🌸',
          body:
              'Your period is predicted to start today. Log your flow and symptoms in SYD FLOW!',
        );
      }

      final daysToOvulation = predictions.daysUntilOvulation;
      if (daysToOvulation == 1) {
        NotificationService.instance.showNotification(
          id: 103,
          title: 'Ovulation Window 💫',
          body:
              'Ovulation phase is predicted tomorrow. Energy levels are peaking!',
        );
      }
    } catch (e) {
      Helpers.log('Notification trigger error: $e');
    }
  }

  /// Collects all confirmed period start dates sorted descending.
  List<DateTime> _getConfirmedStartDates([DateTime? maxDate]) {
    final Map<String, DateTime> uniqueMap = {};
    final cutoff = maxDate ?? DateTime.now();

    // From PeriodRecord subcollection
    for (final rec in _periodRecords) {
      if (!rec.startDate.isAfter(cutoff)) {
        final key =
            '${rec.startDate.year}-${rec.startDate.month}-${rec.startDate.day}';
        uniqueMap[key] = rec.startDate;
      }
    }

    // From daily logs with isPeriodStart == true
    for (final entry in _allLogs.entries) {
      if (entry.value.isPeriodStart) {
        final date = DateTime.tryParse(entry.key);
        if (date != null && !date.isAfter(cutoff)) {
          final key = '${date.year}-${date.month}-${date.day}';
          if (!uniqueMap.containsKey(key)) {
            uniqueMap[key] = date;
          }
        }
      }
    }

    // ── Source 3: Setup Flow anchor ──────────────────────────────────────────
    // ONLY include as a confirmed start if isBaselineOnly is FALSE.
    // When isBaselineOnly = true, the anchor is purely a prediction calibration
    // reference and must NOT count toward adaptive cycle length calculations.
    // This prevents the setup baseline from triggering hasSufficientHistory
    // and skewing the adaptive engine for brand-new users.
    if (!_settings.isBaselineOnly) {
      final anchor = _settings.lastPeriodStart;
      if (!anchor.isAfter(cutoff)) {
        final key = '${anchor.year}-${anchor.month}-${anchor.day}';
        if (!uniqueMap.containsKey(key)) {
          uniqueMap[key] = anchor;
        }
      }
    }

    final list = uniqueMap.values.toList()
      ..sort((a, b) => b.compareTo(a)); // Descending
    return list;
  }

  DateTime? _periodEndForStart(DateTime startDate) {
    final startNorm = DateTime(startDate.year, startDate.month, startDate.day);
    final nextStart = _getConfirmedStartDates()
        .where((date) => date.isAfter(startNorm))
        .fold<DateTime?>(null, (nearest, date) {
          if (nearest == null || date.isBefore(nearest)) return date;
          return nearest;
        });
    final latestPossibleEnd =
        nextStart ?? startNorm.add(const Duration(days: 13));

    for (final record in _periodRecords) {
      final recordStart = DateTime(
        record.startDate.year,
        record.startDate.month,
        record.startDate.day,
      );
      if (recordStart == startNorm && record.endDate != null) {
        final end = record.endDate!;
        final endNorm = DateTime(end.year, end.month, end.day);
        if (!endNorm.isBefore(startNorm) &&
            !endNorm.isAfter(latestPossibleEnd)) {
          return endNorm;
        }
      }
    }

    for (final entry in _allLogs.entries) {
      final date = DateTime.tryParse(entry.key);
      if (date == null || !entry.value.isPeriodEnd) continue;
      final end = DateTime(date.year, date.month, date.day);
      if (!end.isBefore(startNorm) && !end.isAfter(latestPossibleEnd)) {
        return end;
      }
    }
    return null;
  }

  // ── Phase for Calendar Date ───────────────────────────────────────────────

  /// Returns the [CalendarDayState] for any calendar [date], distinguishing
  /// actual user-logged bleeding from predicted phase math windows.
  ///
  /// Visual rules (Clue-style):
  ///   • [CalendarDayState.actualPeriod]    — user logged bleeding OR isPeriodStart on this day
  ///   • [CalendarDayState.predictedPeriod] — FUTURE menstrual-phase days only (grey/soft pink)
  ///   • Past menstrual-phase days (current cycle, no log) — [CalendarDayState.normal] (white)
  ///   • Past menstrual-phase days (historical cycle, within endDate) — [CalendarDayState.actualPeriod]
  ///   • Follicular / luteal / ovulation    — always show phase color (past, today, future)
  CalendarDayState dayStateForCalendarDate(DateTime date) {
    final DateTime dateNorm = DateTime(date.year, date.month, date.day);
    final DateTime today = DateTime.now();
    final DateTime todayNorm = DateTime(today.year, today.month, today.day);

    final String y = dateNorm.year.toString();
    final String m = dateNorm.month.toString().padLeft(2, '0');
    final String d = dateNorm.day.toString().padLeft(2, '0');
    final String key = '$y-$m-$d';

    final DayJournal? log = _allLogs[key];

    // ── Priority 1: Actual logged bleeding or period-start anchor (red) ───────
    // isPeriodStart marks anchor day as red immediately (even before a flow
    // is logged). This handles the "Day 1 is always active" case.
    final bool isUserLoggedBleeding =
        log != null && (log.isBleeding || log.isPeriodStart);
    if (isUserLoggedBleeding) {
      return CalendarDayState.actualPeriod;
    }

    final bool isPastDay = dateNorm.isBefore(todayNorm);

    // ── Priority 2: Phase math ────────────────────────────────────────────────
    final CyclePhase phase = phaseForCalendarDate(dateNorm);

    if (phase == CyclePhase.menstrual) {
      // Menstrual phase is the only phase we selectively suppress for past
      // unlogged days to avoid "ghost" grey boxes from predicted windows.
      if (isPastDay) {
        final confirmedStarts = _getConfirmedStartDates();

        // Sort ASCENDING to correctly identify cycle boundaries.
        final sortedAsc = List<DateTime>.from(confirmedStarts)
          ..sort((a, b) => a.compareTo(b));

        DateTime? ownerCycleStart;

        // Find which cycle this date belongs to (historical or current)
        for (int i = 0; i < sortedAsc.length; i++) {
          final cycleStart = DateTime(
            sortedAsc[i].year,
            sortedAsc[i].month,
            sortedAsc[i].day,
          );
          final nextCycleStart = (i + 1 < sortedAsc.length)
              ? DateTime(
                  sortedAsc[i + 1].year,
                  sortedAsc[i + 1].month,
                  sortedAsc[i + 1].day,
                )
              : null;

          if (!dateNorm.isBefore(cycleStart)) {
            if (nextCycleStart == null || dateNorm.isBefore(nextCycleStart)) {
              ownerCycleStart = cycleStart;
              break;
            }
          }
        }

        if (ownerCycleStart != null) {
          final isCurrentCycle =
              ownerCycleStart ==
              (sortedAsc.isNotEmpty
                  ? DateTime(
                      sortedAsc.last.year,
                      sortedAsc.last.month,
                      sortedAsc.last.day,
                    )
                  : null);

          final endDate = _periodEndForStart(ownerCycleStart);

          if (endDate != null) {
            // Period has a logged end date (applies to historical AND stopped current cycles)
            if (!dateNorm.isAfter(endDate)) {
              return CalendarDayState.actualPeriod;
            }
          } else if (isCurrentCycle && hasActivePeriod) {
            // Period is currently active and hasn't ended yet.
            // Any past date since the start is part of the active period.
            if (!dateNorm.isAfter(todayNorm)) {
              return CalendarDayState.actualPeriod;
            }
          }
        }

        // Past menstrual-phase day that is NOT part of a logged or active period
        // (e.g. a predicted day that didn't happen, or days after flow stopped).
        // Show as follicular (light pink) to seamlessly bridge the gap in the calendar
        // instead of leaving white empty holes.
        return CalendarDayState.follicular;

      }

      // Today or FUTURE menstrual-phase day → predicted period (soft grey/pink).
      return CalendarDayState.predictedPeriod;
    }

    // ── Non-menstrual phases: always show phase color ─────────────────────────
    // These are shown for ALL days — past, today, and future — regardless of
    // whether data was logged. The background color communicates the cycle phase.
    if (phase == CyclePhase.ovulation) {
      final predictions = currentStatus.predictions;
      final ovDate = predictions.ovulationDate;
      if (ovDate.year == dateNorm.year &&
          ovDate.month == dateNorm.month &&
          ovDate.day == dateNorm.day) {
        return CalendarDayState.estimatedOvulation;
      }
      return CalendarDayState.fertileWindow;
    }

    if (phase == CyclePhase.follicular) {
      return CalendarDayState.follicular;
    }

    if (phase == CyclePhase.luteal) {
      return CalendarDayState.luteal;
    }

    return CalendarDayState.normal;
  }

  /// Returns the [CyclePhase] for any calendar [date].
  /// Uses actual flow logs for Clue-style dynamic phase transitions.
  CyclePhase phaseForCalendarDate(DateTime date) {
    // Compute adaptive period length for predicted future cycle shading
    final List<DateTime> confirmedStarts = _getConfirmedStartDates();
    final recordedEnd = _periodEndForStart(_currentStatus.periodStartDate);
    final int adaptivePeriodLen = recordedEnd != null
        ? recordedEnd
              .difference(_currentStatus.periodStartDate)
              .inDays
              .clamp(1, 14)
              .toInt()
        : CycleCalculator.computeAdaptivePeriodLength(
            confirmedStarts: confirmedStarts,
            allLogs: _allLogs,
            fallbackLength: _currentStatus.periodLength,
            cycleLength: _currentStatus.cycleLength,
          );

    return CycleCalculator.phaseForDate(
      date: date,
      anchor: _currentStatus.periodStartDate,
      cycleLength: _currentStatus.cycleLength,
      periodLength: _currentStatus.periodLength,
      confirmedStarts: confirmedStarts,
      allLogs: _allLogs,
      adaptivePeriodLength: adaptivePeriodLen,
    );
  }

  /// Returns the cycle day number for any calendar [date].
  int cycleDayForDate(DateTime date) {
    return CycleCalculator.cycleDayForDate(
      date: date,
      anchor: _currentStatus.periodStartDate,
      cycleLength: _currentStatus.cycleLength,
    );
  }

  // ── Force Refresh ─────────────────────────────────────────────────────────

  /// Forces a recompute without waiting for a new stream event.
  void refresh() => _recompute();

  // ── Self-Healing Cleanup ─────────────────────────────────────────────────

  /// Fix #2+5: Finds any PeriodRecord whose corresponding cycle_log has
  /// [isPeriodStart] == false and deletes it from Firestore.
  ///
  /// This handles:
  /// 1. Legacy data — records created before delete-on-unselect was implemented.
  /// 2. Edge cases — any previous silent delete failures.
  ///
  /// Fire-and-forget (async, non-blocking). Errors are logged only.
  void _cleanupStalePeriodRecords(String uid, Map<String, DayJournal> logsMap) {
    if (_periodRecords.isEmpty) return;

    for (final record in List<PeriodRecord>.from(_periodRecords)) {
      final y = record.startDate.year.toString();
      final m = record.startDate.month.toString().padLeft(2, '0');
      final d = record.startDate.day.toString().padLeft(2, '0');
      final dateKey = '$y-$m-$d';

      final log = logsMap[dateKey];
      // If the log exists and explicitly marks isPeriodStart = false,
      // then the user deselected it — the PeriodRecord is stale, delete it.
      if (log != null && !log.isPeriodStart) {
        CycleService.instance
            .deletePeriodRecord(uid: uid, dateKey: dateKey)
            .then((_) {
              Helpers.log(
                'CycleStateNotifier: cleaned up stale PeriodRecord for $dateKey',
              );
            })
            .catchError((e) {
              Helpers.log('CycleStateNotifier: cleanup error for $dateKey: $e');
            });
      }
    }

    // ── Phantom Baseline Cleanup ─────────────────────────────────────────────
    // If the setup anchor is marked as baseline-only (isBaselineOnly: true),
    // any period record at that date was created by the old setup flow and is
    // a phantom. Auto-delete it and clear the isPeriodStart flag on its
    // companion cycle_log so the adaptive engine sees only real cycles.
    if (!_settings.isBaselineOnly) return;

    final anchor = _settings.lastPeriodStart;
    final anchorKey = CycleService.instance.formatDateKey(
      anchor.year,
      anchor.month,
      anchor.day,
    );

    final hasPhantomRecord = _periodRecords.any((rec) {
      final recKey = CycleService.instance.formatDateKey(
        rec.startDate.year,
        rec.startDate.month,
        rec.startDate.day,
      );
      return recKey == anchorKey;
    });

    if (hasPhantomRecord) {
      // Delete the phantom period record from the periods subcollection.
      CycleService.instance
          .deletePeriodRecord(uid: uid, dateKey: anchorKey)
          .then((_) {
            Helpers.log(
              'CycleStateNotifier: deleted phantom baseline period record: $anchorKey',
            );
          })
          .catchError((e) {
            Helpers.log(
              'CycleStateNotifier: phantom cleanup error for $anchorKey: $e',
            );
          });

      // Also clear isPeriodStart on the companion cycle_log if it exists,
      // so _getConfirmedStartDates Source 2 (logs) also excludes this date.
      final log = logsMap[anchorKey];
      if (log != null && log.isPeriodStart) {
        CycleService.instance
            .saveDailyLog(
              uid: uid,
              dateKey: anchorKey,
              journal: DayJournal(
                flow: log.flow,
                moods: log.moods,
                symptoms: log.symptoms,
                energy: log.energy,
                notes: log.notes,
                isPeriodStart: false, // Clear phantom flag
                isPeriodEnd: false,
              ),
              isPeriodStart: false,
            )
            .then((_) {
              Helpers.log(
                'CycleStateNotifier: cleared phantom isPeriodStart flag on cycle_log: $anchorKey',
              );
            })
            .catchError((e) {
              Helpers.log(
                'CycleStateNotifier: phantom log clear error for $anchorKey: $e',
              );
            });
      }
    }
  }

  // ── Cleanup ───────────────────────────────────────────────────────────────

  void _cancelDataSubscriptions() {
    _profileSub?.cancel();
    _logsSub?.cancel();
    _periodsSub?.cancel();
    _profileSub = null;
    _logsSub = null;
    _periodsSub = null;
    _allLogs = {};
    _periodRecords = [];
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _cancelDataSubscriptions();
    super.dispose();
  }

  /// Permanently deletes all cycle data for the current user.
  Future<void> clearAllData() async {
    final uid = AuthService.instance.currentUser?.uid;
    if (uid == null) return;

    try {
      await CycleService.instance.clearAllCycleData(uid: uid);
      // Data will automatically clear via the active streams, but we can force empty it immediately
      _allLogs.clear();
      _periodRecords.clear();
      refresh();
    } catch (e) {
      Helpers.log('Error in clearAllData: $e');
      rethrow;
    }
  }

}
