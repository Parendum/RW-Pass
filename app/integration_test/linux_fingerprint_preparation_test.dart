import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';

class ObservedPreparationPlatform extends PlatformService {
  final prepared = Completer<void>();
  int scans = 0;
  int stores = 0;
  String? usedTicket;
  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? arguments]) async {
    if (method == 'prepareUnlockSecret') scans++;
    if (method == 'storeUnlockSecret') {
      stores++;
      usedTicket = arguments?['authorization'] as String?;
    }
    final result = await super.invoke<T>(method, arguments);
    if (method == 'prepareUnlockSecret' && !prepared.isCompleted) {
      prepared.complete();
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Checkbox verifies one finger before Unlock with no second scan',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'allowWeak': true,
        'backgroundLock': false,
      });
      final directory = await Directory.systemTemp.createTemp(
        'rw-pass-preparation-',
      );
      final path = '${directory.path}/disposable.kdbx';
      const password = 'disposable-preparation-test-password';
      final platform = ObservedPreparationPlatform();
      final c = VaultController(core: NativeVaultCore(), platform: platform);
      try {
        await c.initialize();
        expect(c.supportsFingerprintPreparation, isTrue);
        expect(await c.unlock(path, password, create: true), isTrue);
        await c.lock();
        await tester.pumpWidget(RWPassApp(controller: c));
        await tester.pumpAndSettle();
        await tester.tap(find.text('disposable.kdbx'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byWidgetPredicate(
            (w) =>
                w is TextField && w.decoration?.labelText == 'Master password',
          ),
          password,
        );
        await tester.ensureVisible(find.byType(CheckboxListTile));
        await tester.tap(find.byType(CheckboxListTile));
        await tester.pump();
        await tester.pump();
        expect(find.text('Confirm your fingerprint'), findsOneWidget);
        debugPrint(
          'RW_PREPARATION: Touch your enrolled finger in the popup. This is the only scan.',
        );
        await platform.prepared.future.timeout(const Duration(seconds: 40));
        await tester.pumpAndSettle();
        expect(
          find.text('Fingerprint confirmed. Unlock to finish setup.'),
          findsOneWidget,
        );
        expect((await c.core.call('status'))['unlocked'], isFalse);
        expect(
          await platform.invoke<bool>('hasUnlockSecret', {'vaultId': path}),
          isFalse,
        );
        await tester.tap(find.text('Unlock'));
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while ((c.vault == null || c.busy) &&
            DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pumpAndSettle();
        expect(c.vault, isNotNull, reason: c.error);
        expect(c.busy, isFalse);
        expect(c.error, isNull);
        expect(platform.scans, 1);
        expect(platform.stores, 1);
        expect(platform.usedTicket, isNotNull);
        expect(
          await platform.invoke<bool>('hasUnlockSecret', {'vaultId': path}),
          isTrue,
        );
        // Consumed confirmation must fail immediately rather than trigger a scan.
        await expectLater(
          platform.invoke('storeUnlockSecret', {
            'vaultId': path,
            'secret': password,
            'allowWeak': true,
            'authorization': platform.usedTicket,
          }),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'authorization_expired',
            ),
          ),
        );
        debugPrint(
          'RW_PREPARATION: One scan completed setup; Unlock opened the vault without another scan.',
        );
      } finally {
        await c.lock();
        await platform.invoke('deleteUnlockSecret', {'vaultId': path});
        await tester.pumpWidget(const SizedBox.shrink());
        await directory.delete(recursive: true);
      }
    },
    skip:
        !Platform.isLinux ||
        !const bool.fromEnvironment('RW_QA_LINUX_FINGERPRINT_PREPARATION'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
