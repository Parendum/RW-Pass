import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:rw_pass/core_bridge.dart';
import 'widget_test.dart' show FakeCore;

class PreparationPlatform extends PlatformService {
  final scan = Completer<String>();
  final save = Completer<bool>();
  final calls = <String>[];
  Map<String, dynamic>? storeArgs;
  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? arguments]) async {
    calls.add(method);
    Object? result;
    switch (method) {
      case 'biometricStatus':
        result = {
          'available': true,
          'label': 'Fingerprint',
          'prepareUnlockSecret': true,
        };
      case 'prepareUnlockSecret':
        result = await scan.future;
      case 'storeUnlockSecret':
        storeArgs = arguments;
        result = await save.future;
      case 'hasUnlockSecret':
        result = false;
      case 'cancelBiometricOperation':
      case 'discardUnlockPreparation':
        result = true;
    }
    return result as T?;
  }
}

class RejectingCore extends FakeCore {
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (op == 'open') throw const CoreException('Wrong master password');
    return super.call(op, args);
  }
}

void main() {
  setUp(
    () => SharedPreferences.setMockInitialValues({
      'lastPath': '/tmp/personal.kdbx',
    }),
  );

  testWidgets(
    'Checkbox scans first; unlock consumes confirmation before showing vault',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final platform = PreparationPlatform();
      final core = FakeCore();
      final c = VaultController(core: core, platform: platform);
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.text('personal.kdbx'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pump();
      await tester.pump();
      expect(find.text('Confirm your fingerprint'), findsOneWidget);
      expect(platform.calls.where((m) => m == 'prepareUnlockSecret').length, 1);
      expect(platform.calls, isNot(contains('storeUnlockSecret')));
      expect(core.requests, isNot(contains('open')));
      platform.scan.complete('one-use-ticket');
      await tester.pumpAndSettle();
      expect(find.text('Confirm your fingerprint'), findsNothing);
      expect(
        find.text('Fingerprint confirmed. Unlock to finish setup.'),
        findsOneWidget,
      );
      await tester.enterText(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == 'Master password',
        ),
        'mock-password',
      );
      await tester.tap(find.text('Unlock'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(platform.storeArgs?['authorization'], 'one-use-ticket');
      expect(c.vault, isNull);
      platform.save.complete(true);
      await tester.pumpAndSettle();
      expect(c.vault, isNotNull);
      expect(c.busy, isFalse);
      expect(platform.calls.where((m) => m == 'prepareUnlockSecret').length, 1);
      expect(platform.calls, isNot(contains('readUnlockSecret')));
      expect(platform.calls, contains('discardUnlockPreparation'));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Cancelling checkbox scan keeps password dialog and checkbox unchecked',
    (tester) async {
      final platform = PreparationPlatform();
      final core = FakeCore();
      final c = VaultController(core: core, platform: platform);
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.text('personal.kdbx'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await tester.pumpAndSettle();
      expect(find.text('Unlock your vault'), findsOneWidget);
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      expect(platform.calls, contains('cancelBiometricOperation'));
      expect(platform.calls, isNot(contains('storeUnlockSecret')));
      expect(core.requests, isNot(contains('open')));
      platform.scan.complete('late-ticket');
      await tester.pump();
      expect(c.busy, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('A wrong password never stores a prepared unlock key', () async {
    final platform = PreparationPlatform()..scan.complete('ticket');
    final c = VaultController(core: RejectingCore(), platform: platform);
    await c.initialize();
    final ticket = await c.prepareFingerprintUnlock('/tmp/personal.kdbx');
    expect(ticket, 'ticket');
    expect(
      await c.unlock(
        '/tmp/personal.kdbx',
        'wrong',
        remember: true,
        fingerprintAuthorization: ticket,
      ),
      isFalse,
    );
    expect(platform.calls, isNot(contains('storeUnlockSecret')));
    expect(c.vault, isNull);
    await c.lock();
    expect(platform.calls, contains('discardUnlockPreparation'));
    c.dispose();
  });
  test(
    'Cancelling prepared storage locks the not-yet-visible core vault',
    () async {
      final platform = PreparationPlatform()..scan.complete('ticket');
      final core = FakeCore();
      final c = VaultController(core: core, platform: platform);
      await c.initialize();
      final ticket = await c.prepareFingerprintUnlock('/tmp/personal.kdbx');
      final opening = c.unlock(
        '/tmp/personal.kdbx',
        'correct',
        remember: true,
        fingerprintAuthorization: ticket,
      );
      await Future<void>.delayed(Duration.zero);
      expect(c.vault, isNull);
      expect(c.biometricSetupPending, isTrue);
      c.cancelBiometricSetup();
      expect(await opening, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(core.requests, contains('lock'));
      expect(c.vault, isNull);
      expect(c.busy, isFalse);
      platform.save.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(c.vault, isNull);
      c.dispose();
    },
  );
}
