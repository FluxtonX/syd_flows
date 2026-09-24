import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_spacing.dart';
import '../../../../core/theme/app_text_styles.dart';
import '../../../../core/widgets/app_bottom_navigation.dart';
import '../../../../core/widgets/gradient_background.dart';
import '../../../../core/services/auth_service.dart';
import '../../../../core/services/export_service.dart';
import '../../../cycle/presentation/widgets/cycle_provider.dart';
import 'about_screen.dart';
import 'edit_profile_screen.dart';
import 'terms_of_service_screen.dart';
import 'privacy_policy_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _pushNotifications = true;
  bool _dailyReminder = true;
  bool _isExporting = false;
  bool _isDeletingAccount = false;
  int _selectedBottomTab = 2; // Profile tab

  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete account?'),
        content: const Text(
          'This permanently deletes your profile, workout history, saved items, notifications, and account data. This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete account'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isDeletingAccount = true;
    });

    try {
      await AuthService.instance.deleteCurrentAccount();
      if (!mounted) return;
      Navigator.of(context).pushNamedAndRemoveUntil('/auth', (_) => false);
    } catch (error) {
      if (!mounted) return;

      final isRecentLoginRequired = error.toString().contains(
        'requires-recent-login',
      );

      if (isRecentLoginRequired) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Session expired. Please log in again to securely delete your account.',
            ),
            backgroundColor: AppColors.wellnessPinkText,
          ),
        );
        // Professionally log out the user and restart the app to the auth screen
        await AuthService.instance.signOut();
        if (!mounted) return;
        Navigator.of(context).pushNamedAndRemoveUntil('/auth', (_) => false);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'We could not delete your account. Please try again.',
            ),
            backgroundColor: AppColors.wellnessPinkText,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isDeletingAccount = false;
        });
      }
    }
  }

  Future<void> _clearCycleData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear Cycle Data?'),
        content: const Text(
          'This will permanently delete all your logged periods, flows, and symptoms from Firebase. This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              'Clear Data',
              style: TextStyle(color: AppColors.wellnessPinkText),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      final cycleNotifier = CycleProvider.ofNullable(context);
      await cycleNotifier?.clearAllData();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('All cycle data cleared successfully.'),
          backgroundColor: AppColors.wellnessBrown,
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Failed to clear cycle data. Please try again.'),
          backgroundColor: AppColors.wellnessPinkText,
        ),
      );
    }
  }

  Future<void> _exportCycleData() async {
    final user = AuthService.instance.currentUser;
    if (user == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please sign in to export your cycle data.'),
          backgroundColor: AppColors.wellnessBrown,
        ),
      );
      return;
    }

    setState(() {
      _isExporting = true;
    });

    try {
      final cycleNotifier = CycleProvider.ofNullable(context);
      final result = await ExportService.instance.exportCycleLogsCsv(
        uid: user.uid,
        settings: cycleNotifier?.settings,
      );

      if (!mounted) return;

      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20.0),
          ),
          backgroundColor: AppColors.white,
          title: Text(
            'Export Successful 📊',
            style: AppTextStyles.titleMedium.copyWith(
              color: AppColors.wellnessBrown,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Successfully exported ${result.recordCount} cycle journal records to CSV.',
                style: AppTextStyles.bodyMedium.copyWith(
                  color: AppColors.wellnessBrown,
                ),
              ),
              const SizedBox(height: 12.0),
              Text(
                'Saved at:\n${result.filePath}',
                style: AppTextStyles.labelSmall.copyWith(
                  color: AppColors.wellnessGray,
                  fontSize: 10.5,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: result.csvContent));
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('CSV content copied to clipboard!'),
                    backgroundColor: AppColors.wellnessBrown,
                    duration: Duration(seconds: 2),
                  ),
                );
              },
              child: Text(
                'Copy CSV',
                style: AppTextStyles.labelLarge.copyWith(
                  color: AppColors.wellnessBrown,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.wellnessBrown,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12.0),
                ),
              ),
              child: const Text('Done', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Export failed: $e'),
          backgroundColor: AppColors.wellnessPinkText,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isExporting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return GradientBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        bottomNavigationBar: AppBottomNavigation(
          currentIndex: _selectedBottomTab,
          onTap: (index) {
            setState(() {
              _selectedBottomTab = index;
            });
            Navigator.pop(context);
          },
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.symmetric(
              horizontal: 20.0,
              vertical: 12.0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Top Custom Header matching Figma
                Row(
                  children: [
                    GestureDetector(
                      onTap: () => Navigator.pop(context),
                      child: Container(
                        width: 42.0,
                        height: 42.0,
                        decoration: BoxDecoration(
                          color: AppColors.white,
                          borderRadius: BorderRadius.circular(12.0),
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.wellnessBrown.withValues(
                                alpha: 0.05,
                              ),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: const Icon(
                          Icons.chevron_left_rounded,
                          color: AppColors.wellnessBrown,
                          size: 26.0,
                        ),
                      ),
                    ),
                    const SizedBox(width: 16.0),
                    Text(
                      'Settings',
                      style: AppTextStyles.headlineMedium.copyWith(
                        color: AppColors.wellnessBrown,
                        fontWeight: FontWeight.bold,
                        fontSize: 24.0,
                      ),
                    ),
                  ],
                ),
                AppSpacing.h24,

                // 1. ACCOUNT Section
                _buildSectionHeader('ACCOUNT'),
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.white,
                    borderRadius: BorderRadius.circular(16.0),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.wellnessBrown.withValues(alpha: 0.03),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      _buildNavigationRow(
                        title: 'Edit Profile & Preferences',
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => const EditProfileScreen(),
                            ),
                          );
                        },
                      ),
                      // Divider(
                      //   color: AppColors.wellnessBrown.withValues(alpha: 0.06),
                      //   height: 1.0,
                      //   indent: 16.0,
                      //   endIndent: 16.0,
                      // ),
                      // _buildNavigationRow(
                      //   title: _isExporting
                      //       ? 'Exporting cycle data...'
                      //       : 'Export Cycle Data (CSV)',
                      //   onTap: _isExporting ? () {} : _exportCycleData,
                      // ),
                      // Divider(
                      //   color: AppColors.wellnessBrown.withValues(alpha: 0.06),
                      //   height: 1.0,
                      //   indent: 16.0,
                      //   endIndent: 16.0,
                      // ),
                      // _buildNavigationRow(
                      //   title: 'Clear Cycle Data',
                      //   onTap: _clearCycleData,
                      // ),
                    ],
                  ),
                ),
                AppSpacing.h24,

                // 1. NOTIFICATIONS Section
                _buildSectionHeader('NOTIFICATIONS'),
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.white,
                    borderRadius: BorderRadius.circular(16.0),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.wellnessBrown.withValues(alpha: 0.03),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      _buildSwitchRow(
                        title: 'Push notifications',
                        value: _pushNotifications,
                        onChanged: (val) {
                          setState(() {
                            _pushNotifications = val;
                          });
                        },
                      ),
                      Divider(
                        color: AppColors.wellnessBrown.withValues(alpha: 0.06),
                        height: 1.0,
                        indent: 16.0,
                        endIndent: 16.0,
                      ),
                      _buildSwitchRow(
                        title: 'Daily move reminder',
                        value: _dailyReminder,
                        onChanged: (val) {
                          setState(() {
                            _dailyReminder = val;
                          });
                        },
                      ),
                    ],
                  ),
                ),
                AppSpacing.h24,

                // 2. ABOUT Section
                _buildSectionHeader('ABOUT'),
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.white,
                    borderRadius: BorderRadius.circular(16.0),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.wellnessBrown.withValues(alpha: 0.03),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      _buildNavigationRow(
                        title: 'About SYD FLOWS',
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => const AboutScreen(),
                            ),
                          );
                        },
                      ),
                      Divider(
                        color: AppColors.wellnessBrown.withValues(alpha: 0.06),
                        height: 1.0,
                        indent: 16.0,
                        endIndent: 16.0,
                      ),
                      _buildNavigationRow(
                        title: 'Terms of Service',
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) =>
                                  const TermsOfServiceScreen(),
                            ),
                          );
                        },
                      ),
                      Divider(
                        color: AppColors.wellnessBrown.withValues(alpha: 0.06),
                        height: 1.0,
                        indent: 16.0,
                        endIndent: 16.0,
                      ),
                      _buildNavigationRow(
                        title: 'Privacy Policy',
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => const PrivacyPolicyScreen(),
                            ),
                          );
                        },
                      ),
                      Divider(
                        color: AppColors.wellnessBrown.withValues(alpha: 0.06),
                        height: 1.0,
                        indent: 16.0,
                        endIndent: 16.0,
                      ),
                      _buildTextRow(title: 'Version', value: '1.0.0'),
                    ],
                  ),
                ),
                AppSpacing.h32,

                // 3. Delete Account Card matching Figma
                GestureDetector(
                  onTap: _isDeletingAccount ? null : _deleteAccount,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20.0,
                      vertical: 18.0,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.white,
                      borderRadius: BorderRadius.circular(16.0),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.wellnessBrown.withValues(
                            alpha: 0.03,
                          ),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: _isDeletingAccount
                        ? const Center(
                            child: SizedBox(
                              height: 18.0,
                              width: 18.0,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.0,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  Color(0xFFC8455B),
                                ),
                              ),
                            ),
                          )
                        : Text(
                            'Delete account',
                            style: AppTextStyles.bodyMedium.copyWith(
                              color: const Color(0xFFC8455B),
                              fontWeight: FontWeight.w600,
                              fontSize: 16.0,
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 24.0),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4.0, bottom: 8.0),
      child: Text(
        title,
        style: AppTextStyles.labelSmall.copyWith(
          color: AppColors.wellnessBrown.withValues(alpha: 0.6),
          fontWeight: FontWeight.w600,
          fontSize: 11.5,
          letterSpacing: 0.8,
        ),
      ),
    );
  }

  Widget _buildSwitchRow({
    required String title,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            title,
            style: AppTextStyles.bodyMedium.copyWith(
              color: AppColors.wellnessBrown,
              fontWeight: FontWeight.w500,
              fontSize: 15.0,
            ),
          ),
          Switch.adaptive(
            value: value,
            onChanged: onChanged,
            activeColor: Colors.white,
            activeTrackColor: const Color(0xFF4B2E16),
            inactiveThumbColor: Colors.white,
            inactiveTrackColor: AppColors.wellnessBrown.withValues(alpha: 0.15),
          ),
        ],
      ),
    );
  }

  Widget _buildNavigationRow({
    required String title,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 16.0),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              title,
              style: AppTextStyles.bodyMedium.copyWith(
                color: AppColors.wellnessBrown,
                fontWeight: FontWeight.w500,
                fontSize: 15.0,
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: AppColors.wellnessBrown.withValues(alpha: 0.6),
              size: 20.0,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTextRow({required String title, required String value}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 16.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            title,
            style: AppTextStyles.bodyMedium.copyWith(
              color: AppColors.wellnessBrown,
              fontWeight: FontWeight.w500,
              fontSize: 15.0,
            ),
          ),
          Text(
            value,
            style: AppTextStyles.bodyMedium.copyWith(
              color: AppColors.wellnessBrown.withValues(alpha: 0.6),
              fontWeight: FontWeight.w500,
              fontSize: 15.0,
            ),
          ),
        ],
      ),
    );
  }
}
