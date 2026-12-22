import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/vault_controller.dart';

// Opt in only on a fresh simulator. Publishing replaces the provider snapshot.
// The receiver test runs after this process has locked and exited.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const mode = String.fromEnvironment('RW_IOS_AUTOFILL_QA');
  testWidgets('Face ID protects a locked iOS vault', (tester) async {
    expect(Platform.isIOS, isTrue);
    expect(Directory.systemTemp.path, contains('/CoreSimulator/Devices/'));
    final controller = VaultController(core: NativeVaultCore());
    final directory = await Directory.systemTemp.createTemp('rw-ios-face-');
    final path = '${directory.path}/biometric.kdbx';
    try {
      controller.biometric = await controller.platform.status(
        'biometricStatus',
      );
      expect(controller.biometric['available'], isTrue);
      expect(controller.biometric['label'], 'Face ID');
      expect(
        await controller.unlock(
          path,
          'disposable-only',
          create: true,
          remember: true,
          name: 'Face ID QA',
        ),
        isTrue,
        reason: controller.error,
      );
      expect(controller.hasSavedUnlockSecret, isTrue, reason: controller.error);
      await controller.lock();
      expect(controller.vault, isNull);
      debugPrint('Face ID QA: reject and cancel');
      expect(await controller.biometricUnlock(vaultPath: path), isFalse);
      expect(controller.vault, isNull);
      debugPrint('Face ID QA: authorize');
      expect(
        await controller.biometricUnlock(vaultPath: path),
        isTrue,
        reason: controller.error,
      );
      expect(controller.vault?.path, path);
      await controller.lock();
    } finally {
      try {
        expect(
          await controller.platform.invoke<bool>('deleteUnlockSecret', {
            'vaultId': path,
          }),
          isTrue,
        );
        expect(
          await controller.platform.invoke<bool>('hasUnlockSecret', {
            'vaultId': path,
          }),
          isFalse,
        );
      } finally {
        controller.dispose();
        await directory.delete(recursive: true);
      }
    }
  }, skip: mode != 'biometric');

  testWidgets('Publish or remove the disposable iOS AutoFill vault', (
    tester,
  ) async {
    expect(Platform.isIOS, isTrue);
    expect(Directory.systemTemp.path, contains('/CoreSimulator/Devices/'));
    final controller = VaultController(core: NativeVaultCore());
    final directory = await Directory.systemTemp.createTemp('rw-ios-qa-');
    try {
      if (mode == 'clear') {
        await controller.setAutofillEnabled(false);
        return;
      }
      final state = await controller.platform.status('autofillStatus');
      final biometrics = await controller.platform.status('biometricStatus');
      debugPrint(
        'AutoFill enabled: ${state["enabled"]}, biometrics available: ${biometrics["available"]}',
      );
      expect(
        state['enabled'],
        isTrue,
        reason: 'Enable RW Pass in iOS AutoFill settings first',
      );
      expect(
        biometrics['available'],
        isTrue,
        reason: 'Enroll Face ID in the simulator',
      );
      expect(
        await controller.unlock(
          '${directory.path}/fixture.kdbx',
          'disposable-only',
          create: true,
          name: 'AutoFill QA',
        ),
        isTrue,
        reason: controller.error,
      );
      expect(
        await controller.mutate('upsert_entry', {
          'entry': {
            'title': 'AutoFill QA',
            'username': 'tester@example.org',
            'password': 'RW-QA-Example-Only-42',
            'url': 'https://login.example.org/',
          },
        }),
        isTrue,
        reason: controller.error,
      );
      await controller.setAutofillEnabled(true);
      expect(controller.autofill, isTrue);
      await controller.lock();
      expect(controller.vault, isNull);
      debugPrint('Disposable AutoFill snapshot published and vault locked');
    } finally {
      controller.dispose();
      await directory.delete(recursive: true);
    }
  }, skip: mode != 'publish' && mode != 'clear');
}
