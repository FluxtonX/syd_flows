import 'package:flutter/material.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_radius.dart';
import '../../../../core/theme/app_text_styles.dart';
import '../../../../core/widgets/gradient_background.dart';

class PrivacyPolicyScreen extends StatelessWidget {
  const PrivacyPolicyScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return GradientBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(
              Icons.chevron_left_rounded,
              color: AppColors.wellnessBrown,
            ),
          ),
          title: Text(
            'Privacy Policy',
            style: AppTextStyles.titleLarge.copyWith(
              color: AppColors.wellnessBrown,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppColors.white,
              borderRadius: AppRadius.r24,
            ),
            child: Text(
              'SYD FLOWS collects the account details you provide, profile information, workout activity, and saved preferences to provide and improve the app. This data is stored in Firebase services used by SYD FLOWS.\n\nWe use camera or photo-library access only when you choose to add a profile photo. Notifications are used only when you enable them.\n\nWe do not sell personal information. You can delete your account and associated in-app data at any time from Settings > Delete account.\n\nFor privacy questions, contact support@sydflow.app.',
              style: AppTextStyles.bodyMedium.copyWith(
                color: AppColors.wellnessGray,
                height: 1.5,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
