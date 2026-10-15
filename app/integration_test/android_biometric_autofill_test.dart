import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

// Run only on a disposable, enrolled emulator using the companion adb driver.
// No production channel shortcuts: every operation uses Android Keystore and
// the system's actual biometric CryptoObject prompt.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('wang.ruiz.rw_pass/platform');
  testWidgets(
    'Android biometric CryptoObject and external Autofill delivery',
    (tester) async {
      expect(Platform.isAndroid, isTrue);
      final status = await channel.invokeMapMethod<String, dynamic>(
        'biometricStatus',
      );
      expect(
        status?['available'],
        isTrue,
        reason: 'Enroll the disposable emulator first',
      );
      expect(status?['weak'], isFalse);
      const vault = 'disposable-enrolled-qa';
      const secret = 'rw-qa-unlock-secret-2026';
      await channel.invokeMethod('deleteUnlockSecret', {'vaultId': vault});
      await channel.invokeMethod('clearAutofill');
      debugPrint('RW_QA_PHASE STORE');
      expect(
        await channel.invokeMethod('storeUnlockSecret', {
          'vaultId': vault,
          'secret': secret,
          'allowWeak': false,
        }),
        isTrue,
      );
      for (var i = 1; i <= 2; i++) {
        debugPrint('RW_QA_PHASE READ_$i');
        expect(
          await channel.invokeMethod('readUnlockSecret', {
            'vaultId': vault,
            'allowWeak': false,
          }),
          secret,
        );
      }
      debugPrint('RW_QA_PHASE CANCEL');
      await expectLater(
        channel.invokeMethod('readUnlockSecret', {
          'vaultId': vault,
          'allowWeak': false,
        }),
        throwsA(isA<PlatformException>()),
      );
      debugPrint('RW_QA_PHASE PUBLISH');
      expect(
        await channel.invokeMethod('publishAutofill', {
          'entries': [
            {
              'id': 'fixture',
              'title': 'QA exact app',
              'username': 'rw-qa-user',
              'password': 'rw-qa-password-2026',
              'url': 'androidapp://wang.ruiz.rwpass.fixture',
            },
            {
              'id': 'decoy',
              'title': 'MUST NOT APPEAR',
              'username': 'decoy-user',
              'password': 'decoy-password',
              'url': 'androidapp://wang.ruiz.rwpass.other',
            },
          ],
        }),
        isTrue,
      );
      Future<void> waitForDriver(String stage) async {
        final marker = File('${Directory.systemTemp.path}/rw-qa-$stage');
        if (await marker.exists()) await marker.delete();
        debugPrint('RW_QA_MARKER ${marker.path}');
        debugPrint('RW_QA_PHASE $stage');
        final deadline = DateTime.now().add(const Duration(minutes: 5));
        while (!await marker.exists()) {
          if (DateTime.now().isAfter(deadline)) {
            fail('adb driver did not verify $stage');
          }
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        expect(await marker.readAsString(), 'PASS');
        await marker.delete();
      }

      await waitForDriver('DELIVERY');
      expect(await channel.invokeMethod('clearAutofill'), isTrue);
      await waitForDriver('CLEARED');
      expect(
        await channel.invokeMethod('deleteUnlockSecret', {'vaultId': vault}),
        isTrue,
      );
      expect(
        await channel.invokeMethod('readUnlockSecret', {'vaultId': vault}),
        isNull,
      );
      debugPrint('RW_QA_PHASE COMPLETE');
    },
    skip: !Platform.isAndroid || !const bool.fromEnvironment('RW_QA_ENROLLED'),
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
