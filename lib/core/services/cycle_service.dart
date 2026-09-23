import 'package:cloud_firestore/cloud_firestore.dart';
import '../utils/helpers.dart';
import '../../features/cycle/data/models/cycle_types.dart';
import '../../features/cycle/data/models/period_record.dart';

class CycleService {
  CycleService._privateConstructor();
  static final CycleService instance = CycleService._privateConstructor();

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// Generate a date key in YYYY-MM-DD format for a given year, month, and day
  String formatDateKey(int year, int month, int day) {
    final m = month.toString().padLeft(2, '0');
    final d = day.toString().padLeft(2, '0');
    return '$year-$m-$d';
  }

  /// Save or update a daily cycle journal entry in Cloud Firestore.
  ///
  /// [isPeriodStart] marks this day as the confirmed start of a new period.
  /// When true, a separate PeriodRecord is ALSO written to the periods subcollection.
  ///
  /// [isPeriodEnd] marks this day as the confirmed end of the active period.
  /// When true, the matching PeriodRecord's endDate is updated in Firestore.
  Future<void> saveDailyLog({
    required String uid,
    required String dateKey,
    required DayJournal journal,
    int? dayNumber,
    bool isPeriodStart = false,
    bool isPeriodEnd = false,
  }) async {
    try {
      final docRef = _db
          .collection('users')
          .doc(uid)
          .collection('cycle_logs')
          .doc(dateKey);

      final logData = <String, dynamic>{
        'dateKey': dateKey,
        'dayNumber': dayNumber,
        'flow': journal.flow,
        'moods': journal.moods,
        'symptoms': journal.symptoms,
        'energy': journal.energy,
        'notes': journal.notes,
        'isPeriodStart': isPeriodStart,
        'isPeriodEnd': isPeriodEnd,
        'updatedAt': FieldValue.serverTimestamp(),
      };

      await docRef.set(logData, SetOptions(merge: true));
      Helpers.log(
        'Saved cycle log to Firestore for dateKey: $dateKey (User: $uid)',
      );

      // When a period start is confirmed, also write to the periods subcollection.
      // When unselected (isPeriodStart is false AND not isPeriodEnd), delete it.
      if (isPeriodStart) {
        final periodDate = DateTime.tryParse(dateKey) ?? DateTime.now();
        await savePeriodRecord(uid: uid, startDate: periodDate);
      } else if (!isPeriodEnd) {
        // Only delete the period record when toggling OFF a period start.
        // isPeriodEnd just updates the existing record, doesn't delete it.
        await deletePeriodRecord(uid: uid, dateKey: dateKey);
      }

      // When period end is confirmed via the log sheet, update the most recent
      // PeriodRecord's endDate field in Firestore.
      if (isPeriodEnd) {
        final endDate = DateTime.tryParse(dateKey);
        if (endDate != null) {
          await _writePeriodEndToRecord(uid: uid, endDate: endDate);
        }
      }
    } catch (e) {
      Helpers.log('Error saving cycle log to Firestore: $e');
      rethrow;
    }
  }

  /// Finds the most recent PeriodRecord that starts before or on [endDate]
  /// and writes the [endDate] to it (only if no endDate is already recorded).
  Future<void> _writePeriodEndToRecord({
    required String uid,
    required DateTime endDate,
  }) async {
    try {
      final endNorm = DateTime(endDate.year, endDate.month, endDate.day);
      final endKey = formatDateKey(endNorm.year, endNorm.month, endNorm.day);

      final snapshot = await _db
          .collection('users')
          .doc(uid)
          .collection('periods')
          .orderBy('startDate', descending: true)
          .get();

      for (final doc in snapshot.docs) {
        final startDateStr = doc.data()['startDate'] as String?;
        if (startDateStr == null) continue;
        final startDate = DateTime.tryParse(startDateStr);
        if (startDate == null) continue;
        final startNorm = DateTime(
          startDate.year,
          startDate.month,
          startDate.day,
        );

        if (!startNorm.isAfter(endNorm)) {
          final existingEnd = doc.data()['endDate'] as String?;
          if (existingEnd == null || existingEnd.isEmpty) {
            final duration = endNorm.difference(startNorm).inDays + 1;
            await doc.reference.set({
              'endDate': endKey,
              'duration': duration,
              'updatedAt': FieldValue.serverTimestamp(),
            }, SetOptions(merge: true));
            Helpers.log(
              'Updated period end: $startDateStr → $endKey (${duration}d, User: $uid)',
            );
          }
          break;
        }
      }
    } catch (e) {
      Helpers.log('Error writing period end to record: $e');
      // Non-fatal
    }
  }

  /// Delete a confirmed period record from the periods subcollection.
  ///
  /// Firestore path: users/{uid}/periods/{dateKey}
  Future<void> deletePeriodRecord({
    required String uid,
    required String dateKey,
  }) async {
    try {
      final docRef = _db
          .collection('users')
          .doc(uid)
          .collection('periods')
          .doc(dateKey);

      await docRef.delete();
      Helpers.log('Deleted period record for dateKey: $dateKey (User: $uid)');
    } catch (e) {
      Helpers.log('Error deleting period record: $e');
      // Non-fatal
    }
  }

  /// Write a confirmed period start to the periods subcollection.
  ///
  /// Firestore path: users/{uid}/periods/{dateKey}
  Future<void> savePeriodRecord({
    required String uid,
    required DateTime startDate,
    DateTime? endDate,
  }) async {
    try {
      final y = startDate.year.toString();
      final m = startDate.month.toString().padLeft(2, '0');
      final d = startDate.day.toString().padLeft(2, '0');
      final periodId = '$y-$m-$d';

      final docRef = _db
          .collection('users')
          .doc(uid)
          .collection('periods')
          .doc(periodId);

      final data = <String, dynamic>{
        'startDate': periodId,
        if (endDate != null)
          'endDate':
              '${endDate.year}-${endDate.month.toString().padLeft(2, '0')}-${endDate.day.toString().padLeft(2, '0')}',
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      };

      await docRef.set(data, SetOptions(merge: true));
      Helpers.log('Saved period record: $periodId (User: $uid)');
    } catch (e) {
      Helpers.log('Error saving period record: $e');
      // Non-fatal
    }
  }

  /// Records the user-confirmed final day of an existing period without
  /// changing its start-date document ID or creating a new cycle anchor.
  Future<void> savePeriodEnd({
    required String uid,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    final start = DateTime(startDate.year, startDate.month, startDate.day);
    final end = DateTime(endDate.year, endDate.month, endDate.day);
    if (end.isBefore(start)) {
      throw ArgumentError.value(
        endDate,
        'endDate',
        'Cannot be before startDate',
      );
    }

    final startKey = formatDateKey(start.year, start.month, start.day);
    final endKey = formatDateKey(end.year, end.month, end.day);
    final duration = end.difference(start).inDays + 1;

    await _db
        .collection('users')
        .doc(uid)
        .collection('periods')
        .doc(startKey)
        .set({
          'startDate': startKey,
          'endDate': endKey,
          'duration': duration,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
  }

  /// Streams the user's confirmed period records in descending chronological order.
  Stream<List<PeriodRecord>> streamPeriodRecords(String uid) {
    return _db
        .collection('users')
        .doc(uid)
        .collection('periods')
        .orderBy('startDate', descending: true)
        .snapshots()
        .map((snapshot) {
          return snapshot.docs
              .map((doc) => PeriodRecord.fromFirestore(doc))
              .toList();
        })
        .handleError((e) {
          Helpers.log('Period records stream closed on auth change: $e');
          return <PeriodRecord>[];
        });
  }

  /// Stream daily cycle logs for a user from Cloud Firestore
  Stream<Map<String, DayJournal>> streamCycleLogs(String uid) {
    return _db
        .collection('users')
        .doc(uid)
        .collection('cycle_logs')
        .snapshots()
        .map((snapshot) {
          final Map<String, DayJournal> result = {};
          for (final doc in snapshot.docs) {
            final data = doc.data();
            final flow = data['flow'] as String?;
            final moods = List<String>.from(data['moods'] ?? []);
            final symptoms = List<String>.from(data['symptoms'] ?? []);
            final energy = (data['energy'] as num?)?.toDouble() ?? 0.6;
            final notes = (data['notes'] as String?) ?? '';
            final isPeriodStart = (data['isPeriodStart'] as bool?) ?? false;
            final isPeriodEnd = (data['isPeriodEnd'] as bool?) ?? false;

            result[doc.id] = DayJournal(
              flow: flow,
              moods: moods,
              symptoms: symptoms,
              energy: energy,
              notes: notes,
              isPeriodStart: isPeriodStart,
              isPeriodEnd: isPeriodEnd,
            );
          }
          return result;
        })
        .handleError((e) {
          Helpers.log('Cycle logs stream closed on auth change: $e');
          return <String, DayJournal>{};
        });
  }

  /// Fetch user cycle logs for a specific month and year
  Future<Map<int, DayJournal>> getMonthLogs({
    required String uid,
    required int year,
    required int month,
  }) async {
    try {
      final snapshot = await _db
          .collection('users')
          .doc(uid)
          .collection('cycle_logs')
          .get();

      final Map<int, DayJournal> monthLogs = {};
      final monthPrefix = '$year-${month.toString().padLeft(2, '0')}';

      for (final doc in snapshot.docs) {
        if (doc.id.startsWith(monthPrefix)) {
          final data = doc.data();
          final parts = doc.id.split('-');
          if (parts.length == 3) {
            final day = int.tryParse(parts[2]);
            if (day != null) {
              monthLogs[day] = DayJournal(
                flow: data['flow'] as String?,
                moods: List<String>.from(data['moods'] ?? []),
                symptoms: List<String>.from(data['symptoms'] ?? []),
                energy: (data['energy'] as num?)?.toDouble() ?? 0.6,
                notes: (data['notes'] as String?) ?? '',
                isPeriodStart: (data['isPeriodStart'] as bool?) ?? false,
                isPeriodEnd: (data['isPeriodEnd'] as bool?) ?? false,
              );
            }
          }
        }
      }
      return monthLogs;
    } catch (e) {
      Helpers.log('Error fetching month logs from Firestore: $e');
      return {};
    }
  }

  /// Fetch all historical user cycle logs for data export (CSV)
  Future<Map<String, DayJournal>> fetchAllCycleLogs(String uid) async {
    try {
      final snapshot = await _db
          .collection('users')
          .doc(uid)
          .collection('cycle_logs')
          .get();

      final Map<String, DayJournal> logsMap = {};
      for (final doc in snapshot.docs) {
        final data = doc.data();
        logsMap[doc.id] = DayJournal(
          flow: data['flow'] as String?,
          moods: List<String>.from(data['moods'] ?? []),
          symptoms: List<String>.from(data['symptoms'] ?? []),
          energy: (data['energy'] as num?)?.toDouble() ?? 0.6,
          notes: (data['notes'] as String?) ?? '',
          isPeriodStart: (data['isPeriodStart'] as bool?) ?? false,
          isPeriodEnd: (data['isPeriodEnd'] as bool?) ?? false,
        );
      }
      return logsMap;
    } catch (e) {
      Helpers.log('Error fetching all cycle logs for export: $e');
      return {};
    }
  }

  /// Permanently deletes all cycle logs and periods for a user.
  Future<void> clearAllCycleData({required String uid}) async {
    try {
      final userRef = _db.collection('users').doc(uid);
      
      // Delete all cycle_logs
      final logsSnapshot = await userRef.collection('cycle_logs').get();
      final logsBatch = _db.batch();
      for (var doc in logsSnapshot.docs) {
        logsBatch.delete(doc.reference);
      }
      await logsBatch.commit();
      
      // Delete all periods
      final periodsSnapshot = await userRef.collection('periods').get();
      final periodsBatch = _db.batch();
      for (var doc in periodsSnapshot.docs) {
        periodsBatch.delete(doc.reference);
      }
      await periodsBatch.commit();
      
      Helpers.log('Successfully cleared all cycle data for User: $uid');
    } catch (e) {
      Helpers.log('Error clearing cycle data: $e');
      rethrow;
    }
  }

}
