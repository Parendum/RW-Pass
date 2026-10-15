import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';

// Opt-in hardware acceptance test. Requires a person with an enrolled finger.
// Only preferences are isolated; Rust, fprintd and Secret Service are real.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Linux fingerprint remembers and reopens a real encrypted vault',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final directory = await Directory.systemTemp.createTemp(
        'rw-pass-finger-',
      );
      final path = '${directory.path}/disposable.kdbx';
      final controller = VaultController(core: NativeVaultCore());
      var remembered = false;
      const checkRejection = bool.fromEnvironment(
        'RW_QA_FINGERPRINT_REJECTION',
      );
      const steps = checkRejection ? 3 : 2;
      Future<void> prompt(String text) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(40),
                  child: Text(
                    text,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 28),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        debugPrint('RW_FINGERPRINT: $text');
      }

      try {
        await controller.initialize();
        expect(controller.biometric['available'], isTrue);
        expect(controller.biometric['weak'], isTrue);
        expect(
          await PlatformService.channel.invokeMethod('hasUnlockSecret', {
            'vaultId': path,
          }),
          isFalse,
        );
        await expectLater(
          PlatformService.channel.invokeMethod('readUnlockSecret', {
            'vaultId': path,
            'allowWeak': false,
          }),
          throwsA(isA<PlatformException>()),
        );
        controller.allowWeak = true;
        controller.backgroundLock = false;
        await prompt(
          '1 / $steps — Touch your enrolled finger\n'
          'Save a disposable test vault key in KDE Wallet.',
        );
        remembered = true; // Cleanup also runs if storing partly succeeds.
        expect(
          await controller.unlock(
            path,
            'disposable-hardware-test-passphrase',
            create: true,
            name: 'Fingerprint test',
            remember: true,
          ),
          isTrue,
          reason: controller.error,
        );
        expect(controller.error, isNull);
        expect(controller.vault!.name, 'Fingerprint test');
        expect(
          await PlatformService.channel.invokeMethod('hasUnlockSecret', {
            'vaultId': path,
          }),
          isTrue,
        );
        await controller.lock();
        expect((await controller.core.call('status'))['unlocked'], isFalse);
        if (checkRejection) {
          await prompt(
            'Saved-key check passed. Lift your finger.\n'
            'The wrong-finger check starts in 5 seconds.',
          );
          await Future<void>.delayed(const Duration(seconds: 5));
          await prompt(
            '2 / 3 — Touch an UNENROLLED finger\n'
            'The vault must stay locked and report a non-match.',
          );
          await expectLater(
            PlatformService.channel.invokeMethod('readUnlockSecret', {
              'vaultId': path,
              'allowWeak': true,
            }),
            throwsA(
              isA<PlatformException>()
                  .having((error) => error.code, 'code', 'fingerprint_no_match')
                  .having(
                    (error) => error.message,
                    'message',
                    'Fingerprint not recognized. Try again.',
                  ),
            ),
          );
          expect((await controller.core.call('status'))['unlocked'], isFalse);
          expect(
            await PlatformService.channel.invokeMethod('hasUnlockSecret', {
              'vaultId': path,
            }),
            isTrue,
          );
        }
        await prompt(
          'Previous check passed. Lift your finger.\n'
          'The final unlock check starts in 5 seconds.',
        );
        await Future<void>.delayed(const Duration(seconds: 5));
        await prompt(
          '$steps / $steps — Touch your enrolled finger again\n'
          'Unlock the encrypted test vault with the saved key.',
        );
        expect(
          await controller.biometricUnlock(),
          isTrue,
          reason: controller.error,
        );
        expect(controller.vault!.name, 'Fingerprint test');
        expect((await controller.core.call('status'))['unlocked'], isTrue);
        await controller.lock();
        expect(
          await PlatformService.channel.invokeMethod('deleteUnlockSecret', {
            'vaultId': path,
          }),
          isTrue,
        );
        remembered = false;
        expect(
          await PlatformService.channel.invokeMethod('hasUnlockSecret', {
            'vaultId': path,
          }),
          isFalse,
        );
        await prompt(
          'Fingerprint unlock passed.\n'
          'The disposable vault key has been removed.',
        );
        await Future<void>.delayed(const Duration(seconds: 2));
      } finally {
        try {
          if (remembered) {
            await PlatformService.channel.invokeMethod('deleteUnlockSecret', {
              'vaultId': path,
            });
          }
        } finally {
          await controller.lock();
          controller.dispose();
          await directory.delete(recursive: true);
        }
      }
    },
    skip:
        !Platform.isLinux ||
        !const bool.fromEnvironment('RW_QA_LINUX_FINGERPRINT'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
