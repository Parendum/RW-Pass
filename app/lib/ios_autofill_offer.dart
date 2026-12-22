import 'dart:async';
import 'package:flutter/material.dart';
import 'vault_controller.dart';

/// Open only after the unlock dialog has finished. The vault home dismisses
/// this route on lock, including when iOS sends RW Pass to the background.
Future<void> offerIosAutofill(
  BuildContext context,
  VaultController controller,
) async {
  if (!controller.shouldOfferAutofill) return;
  final path = controller.vault!.path;
  final session = controller.sessionRevision;
  bool current() =>
      controller.sessionRevision == session && controller.vault?.path == path;
  final replaces = controller.preferences?.getBool('autofill') == true;
  var working = false;
  String? error;
  var needsSettings = controller.autofillInfo['enabled'] != true;

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        Future<void> enable() async {
          if (working || !current()) return;
          final consented = !needsSettings;
          update(() {
            working = true;
            error = null;
          });
          try {
            final status = await controller.platform
                .status('autofillStatus')
                .timeout(controller.nativeMetadataTimeout);
            if (!context.mounted || !current()) return;
            controller.autofillInfo = status;
            needsSettings = status['enabled'] != true;
            // Opening Settings is never consent to publish a vault.
            if (!consented && !needsSettings) {
              update(() => working = false);
              return;
            }
            if (needsSettings) {
              final opened = await controller.platform.invoke<bool>(
                'configureAutofill',
              );
              if (!context.mounted || !current()) return;
              update(() {
                working = false;
                needsSettings = opened != true;
                error = opened == true
                    ? null
                    : 'Enable RW Pass in system AutoFill settings, then try again.';
              });
              return;
            }
            await controller.setAutofillEnabled(true);
            if (!context.mounted || !current()) return;
            Navigator.pop(context);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('AutoFill is ready for this vault.'),
              ),
            );
          } catch (_) {
            if (!context.mounted || !current()) return;
            update(() {
              working = false;
              error =
                  'Could not set up AutoFill. Check that RW Pass is enabled in system settings and try again.';
            });
          }
        }

        return AlertDialog(
          scrollable: true,
          icon: const Icon(Icons.password_rounded, size: 32),
          title: const Text('Use this vault for AutoFill?'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Fill passwords in Safari and apps with ${controller.biometric['label'] ?? 'biometrics'}, even when RW Pass is locked.',
                ),
                const SizedBox(height: 12),
                const Text(
                  'RW Pass protects a copy of your logins in Keychain and shares websites and usernames with the system for suggestions.',
                ),
                if (replaces) ...[
                  const SizedBox(height: 12),
                  const Text(
                    'This replaces the vault currently used for AutoFill.',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ],
                const SizedBox(height: 12),
                Text(
                  needsSettings
                      ? 'First, enable RW Pass in system AutoFill settings. Then return to this vault to finish.'
                      : 'You can change this later in Settings → Autofill.',
                ),
                if (error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: working
                  ? null
                  : () {
                      if (!current()) return;
                      unawaited(controller.dismissAutofillOffer(path));
                      Navigator.pop(context);
                    },
              child: const Text('Not now'),
            ),
            FilledButton(
              onPressed: working ? null : enable,
              child: working
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(needsSettings ? 'Open Settings' : 'Enable AutoFill'),
            ),
          ],
        );
      },
    ),
  );
}
