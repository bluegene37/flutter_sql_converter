import 'package:flutter/material.dart';

import '../app_info.dart';
import '../services/update/update_controller.dart';
import '../services/update/update_service.dart';
import '../theme/app_theme.dart';
// Gene - Dec, 4, 2026: Match header update check button to neumorphic icon buttons
import 'neumorphic.dart';

/// Header icon that runs a user-triggered update check, styled like the
/// other header buttons. When an update is found the [UpdateGate] listener
/// opens the dialog; this button only gives feedback for the quiet outcomes
/// (up to date, offline).
class UpdateCheckButton extends StatelessWidget {
  const UpdateCheckButton({super.key, required this.controller});

  final UpdateController controller;

  Future<void> _check(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    await controller.checkManually();

    final status = controller.lastResult?.status;
    if (status == UpdateStatus.upToDate) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '${AppInfo.appName} ${controller.currentVersion} is up to date.',
          ),
        ),
      );
    } else if (status == UpdateStatus.failed) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Could not check for updates. Are you online?'),
        ),
      );
    }
  }

  // Gene - Dec, 5, 2026: hide update check button in Store builds
  // @override
  // Widget build(BuildContext context) {
  //   final colors = AppColors.of(context);
  @override
  Widget build(BuildContext context) {
    if (controller.updatesDisabled) return const SizedBox.shrink();
    final colors = AppColors.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final isChecking = controller.isChecking;
        // Gene - Dec, 4, 2026: Use NeuInteractive so header update check matches other header controls
        return NeuInteractive(
          tooltip: 'Check for updates',
          borderRadius: 10,
          depth: NeuDepth.subtle,
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
          onTap: isChecking ? null : () => _check(context),
          child: isChecking
              ? SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colors.accent,
                  ),
                )
              : Icon(
                  Icons.system_update_alt_rounded,
                  size: 15,
                  color: colors.textSecondary,
                ),
        );
        /*
        return Tooltip(
          message: 'Check for updates',
          child: InkWell(
            onTap: isChecking ? null : () => _check(context),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              decoration: BoxDecoration(
                color: colors.cardBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: colors.border),
              ),
              child: isChecking
                  ? SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.accent,
                      ),
                    )
                  : Icon(
                      Icons.system_update_alt_rounded,
                      size: 15,
                      color: colors.textSecondary,
                    ),
            ),
          ),
        );
        */
      },
    );
  }
}
