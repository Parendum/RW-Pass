import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ObservedNativePlatform extends PlatformService {
  final storing = Completer<void>();
  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? arguments]) {
    final result = super.invoke<T>(method, arguments);
    if (method == 'storeUnlockSecret' && !storing.isCompleted) {
      storing.complete();
    }
    return result;
  }
}

// Real reader cancellation with disposable identifiers; no finger scan needed.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Linux fingerprint cancellation releases the reader and saves no key',
    (tester) async {
      final directory = await Directory.systemTemp.createTemp(
        'rw-pass-cancel-',
      );
      final args = {'vaultId': '${directory.path}/never-created.kdbx'};
      try {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Center(
                child: Text(
                  'Automatic fingerprint cancellation check.\nPlease do not touch the reader.',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final status = await PlatformService.channel
            .invokeMapMethod<String, dynamic>('biometricStatus');
        expect(status?['available'], isTrue);
        // A second attempt verifies that cancelling also releases the device.
        for (var attempt = 0; attempt < 2; attempt++) {
          final outcome = PlatformService.channel
              .invokeMethod<Object?>('storeUnlockSecret', {
                ...args,
                'allowWeak': true,
                'secret': 'disposable-cancellation-check',
              })
              .then<Object?>(
                (value) => value,
                onError: (Object error) => error,
              );
          await Future<void>.delayed(const Duration(seconds: 2));
          expect(
            await PlatformService.channel.invokeMethod<bool>(
              'cancelBiometricOperation',
            ),
            isTrue,
          );
          final result = await outcome.timeout(const Duration(seconds: 5));
          expect(
            result,
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'authentication_cancelled',
            ),
          );
          // Allow cancellation cleanup to finish before the next Claim call.
          await Future<void>.delayed(const Duration(seconds: 1));
          expect(
            await PlatformService.channel.invokeMethod<bool>(
              'hasUnlockSecret',
              args,
            ),
            isFalse,
          );
        }
      } finally {
        await PlatformService.channel.invokeMethod('cancelBiometricOperation');
        await PlatformService.channel.invokeMethod('deleteUnlockSecret', args);
        await directory.delete();
      }
    },
    skip:
        !Platform.isLinux ||
        !const bool.fromEnvironment('RW_QA_LINUX_FINGERPRINT_CANCELLATION'),
    timeout: const Timeout(Duration(seconds: 40)),
  );
  testWidgets(
    'Lock during fingerprint setup permits a fresh password unlock',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final directory = await Directory.systemTemp.createTemp(
        'rw-pass-lock-cancel-',
      );
      final path = '${directory.path}/disposable.kdbx';
      final platform = ObservedNativePlatform();
      final controller = VaultController(
        core: NativeVaultCore(),
        platform: platform,
      );
      try {
        await controller.initialize();
        controller.allowWeak = true;
        controller.backgroundLock = false;
        final opening = controller.unlock(
          path,
          'disposable-lock-cancellation-password',
          create: true,
          remember: true,
        );
        await platform.storing.future.timeout(const Duration(seconds: 10));
        expect(controller.vault, isNotNull);
        expect(controller.busy, isTrue);
        await Future<void>.delayed(const Duration(seconds: 2));
        await controller.lock().timeout(const Duration(seconds: 5));
        expect(controller.busy, isFalse);
        expect(controller.vault, isNull);
        expect((await controller.core.call('status'))['unlocked'], isFalse);
        expect(
          await controller
              .unlock(path, 'disposable-lock-cancellation-password')
              .timeout(const Duration(seconds: 10)),
          isTrue,
          reason: controller.error,
        );
        await opening.timeout(const Duration(seconds: 5));
        expect(controller.busy, isFalse);
        expect(controller.error, isNull);
        expect(controller.vault, isNotNull);
        expect(
          await platform.invoke<bool>('hasUnlockSecret', {'vaultId': path}),
          isFalse,
        );
      } finally {
        await platform.invoke('cancelBiometricOperation');
        await controller.lock();
        await platform.invoke('deleteUnlockSecret', {'vaultId': path});
        controller.dispose();
        await directory.delete(recursive: true);
      }
    },
    skip:
        !Platform.isLinux ||
        !const bool.fromEnvironment('RW_QA_LINUX_FINGERPRINT_CANCELLATION'),
    timeout: const Timeout(Duration(seconds: 40)),
  );
}
