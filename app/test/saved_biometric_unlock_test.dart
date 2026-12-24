import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/saved_biometric_unlock_dialog.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'biometric_presence_test.dart' show SavedKeyPlatform, vaultPath;
import 'desktop_lifecycle_test.dart' show IsolatedBridge;
import 'widget_test.dart' show FakeCore;

class UnlockPlatform extends SavedKeyPlatform {
  final arguments = <(String, Map<String, dynamic>)>[];

  @override
  Future<Map<String, dynamic>> status(String method) async => {
    ...await super.status(method),
    // TargetPlatformVariant does not change dart:io's host platform. Use the
    // same fingerprint label for these fixtures on every test host.
    if (method == 'biometricStatus') 'label': 'Fingerprint',
  };
  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? args]) {
    arguments.add((method, Map.from(args ?? {})));
    return super.invoke(method, args);
  }
}

class DelayedAcceptController extends VaultController {
  DelayedAcceptController(FakeCore core, UnlockPlatform platform)
    : super(core: core, platform: platform);
  final accepted = Completer<void>();
  final finishAccept = Completer<void>();
  @override
  Future<void> accept(dynamic data, {int? epoch, bool resetIdle = true}) async {
    await super.accept(data, epoch: epoch, resetIdle: resetIdle);
    accepted.complete();
    await finishAccept.future;
  }
}

Future<(VaultController, FakeCore, IsolatedBridge)> browserPrompt(
  WidgetTester tester,
  UnlockPlatform platform, {
  VaultController Function(FakeCore, UnlockPlatform)? controllerFactory,
}) async {
  final core = FakeCore();
  final c =
      controllerFactory?.call(core, platform) ??
      VaultController(core: core, platform: platform);
  final bridge = IsolatedBridge();
  await tester.pumpWidget(
    MaterialApp(
      home: VaultHome(controller: c, browserBridge: bridge),
    ),
  );
  await tester.pumpAndSettle();
  await bridge.unlock!();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
  return (c, core, bridge);
}

Future<void> closeFixture(WidgetTester tester) async {
  final c = tester.widget<VaultHome>(find.byType(VaultHome)).controller;
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  c?.dispose();
}

Finder get passwordField => find.byWidgetPredicate(
  (widget) =>
      widget is TextField && widget.decoration?.labelText == 'Master password',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const desktop = MethodChannel('rw_pass/desktop');
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'lastPath': vaultPath,
      'browserEnabled': true,
      'browserExtension': 'keepassxc',
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(desktop, (_) async => true);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(desktop, null);
  });

  testWidgets(
    'browser uses existing key once; repeated requests never reenroll',
    (tester) async {
      final platform = UnlockPlatform()
        ..keys[vaultPath] = 'saved-password'
        ..pendingRead = Completer<String>();
      final (c, core, bridge) = await browserPrompt(tester, platform);
      expect(find.byType(SavedBiometricUnlockDialog), findsOneWidget);
      expect(
        find.text('Touch your fingerprint reader to unlock.'),
        findsOneWidget,
      );
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(
        platform.calls.where((method) => method == 'readUnlockSecret'),
        hasLength(1),
      );
      await bridge.unlock!();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(SavedBiometricUnlockDialog), findsOneWidget);
      expect(
        platform.calls.where((method) => method == 'readUnlockSecret'),
        hasLength(1),
      );
      platform.pendingRead!.complete('saved-password');
      await tester.pumpAndSettle();
      expect(c.vault?.path, vaultPath);
      expect(find.byType(SavedBiometricUnlockDialog), findsNothing);
      expect(
        core.arguments[core.requests.indexOf('open')]['password'],
        'saved-password',
      );
      expect(platform.calls, isNot(contains('storeUnlockSecret')));
      expect(platform.calls, isNot(contains('prepareUnlockSecret')));
      await closeFixture(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'password fallback cancels scan and offers reuse without reenrollment',
    (tester) async {
      final platform = UnlockPlatform()
        ..keys[vaultPath] = 'saved-password'
        ..pendingRead = Completer<String>();
      final (c, core, _) = await browserPrompt(tester, platform);
      await tester.tap(find.byKey(const ValueKey('saved-biometric-password')));
      await tester.pumpAndSettle();
      expect(c.busy, isFalse);
      expect(passwordField, findsOneWidget);
      expect(find.byKey(const ValueKey('use-saved-biometric')), findsOneWidget);
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(platform.calls, contains('cancelBiometricOperation'));
      await tester.enterText(passwordField, 'typed-password');
      await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
      await tester.pumpAndSettle();
      platform.pendingRead!.complete('late-stale-secret');
      await tester.pump();
      expect(c.vault, isNotNull);
      expect(core.requests.where((request) => request == 'open'), hasLength(1));
      expect(
        core.arguments[core.requests.indexOf('open')]['password'],
        'typed-password',
      );
      await closeFixture(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'wrong finger waits for explicit retry and then unlocks',
    (tester) async {
      final platform = UnlockPlatform()
        ..keys[vaultPath] = 'saved-password'
        ..pendingRead = Completer<String>();
      final (c, core, _) = await browserPrompt(tester, platform);
      platform.pendingRead!.completeError(
        PlatformException(code: 'fingerprint_no_match'),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SavedBiometricUnlockDialog),
          matching: find.textContaining('Fingerprint not recognized'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('saved-biometric-retry')),
        findsOneWidget,
      );
      expect(core.requests, isNot(contains('open')));
      expect(
        platform.calls.where((method) => method == 'readUnlockSecret'),
        hasLength(1),
      );
      platform.pendingRead = Completer<String>();
      await tester.tap(find.byKey(const ValueKey('saved-biometric-retry')));
      await tester.pump();
      expect(
        platform.calls.where((method) => method == 'readUnlockSecret'),
        hasLength(2),
      );
      platform.pendingRead!.complete('saved-password');
      await tester.pumpAndSettle();
      expect(c.vault, isNotNull);
      expect(platform.calls, isNot(contains('storeUnlockSecret')));
      await closeFixture(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'cancel keeps vault locked and ignores late native success',
    (tester) async {
      final platform = UnlockPlatform()
        ..keys[vaultPath] = 'saved-password'
        ..pendingRead = Completer<String>();
      final (c, core, _) = await browserPrompt(tester, platform);
      await tester.tap(find.byKey(const ValueKey('saved-biometric-cancel')));
      await tester.pumpAndSettle();
      expect(find.byType(SavedBiometricUnlockDialog), findsNothing);
      expect(passwordField, findsNothing);
      expect(c.vault, isNull);
      expect(c.busy, isFalse);
      platform.pendingRead!.complete('late-stale-secret');
      await tester.pump();
      expect(core.requests, isNot(contains('open')));
      await closeFixture(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  for (final otherSaved in [false, true]) {
    testWidgets(
      'selected vault without key offers setup, never another vault key ($otherSaved)',
      (tester) async {
        final platform = UnlockPlatform();
        if (otherSaved) platform.keys['/tmp/other.kdbx'] = 'other-secret';
        final (_, core, _) = await browserPrompt(tester, platform);
        await tester.pumpAndSettle();
        expect(passwordField, findsOneWidget);
        expect(find.byType(SavedBiometricUnlockDialog), findsNothing);
        expect(find.byType(CheckboxListTile), findsOneWidget);
        expect(platform.calls, isNot(contains('readUnlockSecret')));
        expect(core.requests, isNot(contains('open')));
        expect(
          platform.arguments
              .where((call) => call.$1 == 'hasUnlockSecret')
              .every((call) => call.$2['vaultId'] == vaultPath),
          isTrue,
        );
        await closeFixture(tester);
      },
      variant: const TargetPlatformVariant({TargetPlatform.linux}),
    );
  }

  testWidgets(
    'deleted key hides retry; password fallback permits setup after exact recheck',
    (tester) async {
      final platform = UnlockPlatform()
        ..keys[vaultPath] = 'saved-password'
        ..pendingRead = Completer<String>();
      await browserPrompt(tester, platform);
      platform.keys.clear();
      platform.pendingRead!.completeError(
        PlatformException(code: 'unlock_key_missing'),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('saved-biometric-retry')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('saved-biometric-password')));
      await tester.pumpAndSettle();
      expect(passwordField, findsOneWidget);
      expect(find.byKey(const ValueKey('use-saved-biometric')), findsNothing);
      expect(find.byType(CheckboxListTile), findsOneWidget);
      await closeFixture(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'unknown metadata never offers saved-key replacement',
    (tester) async {
      final platform = UnlockPlatform()
        ..probeError = PlatformException(code: 'platform_error');
      await browserPrompt(tester, platform);
      await tester.pumpAndSettle();
      expect(passwordField, findsOneWidget);
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(find.byType(SavedBiometricUnlockDialog), findsNothing);
      expect(platform.calls, isNot(contains('readUnlockSecret')));
      await closeFixture(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'welcome fingerprint action uses the same visible cancellable prompt',
    (tester) async {
      final platform = UnlockPlatform()
        ..keys[vaultPath] = 'saved-password'
        ..pendingRead = Completer<String>();
      await browserPrompt(tester, platform);
      await tester.tap(find.byKey(const ValueKey('saved-biometric-cancel')));
      await tester.pumpAndSettle();
      platform.pendingRead = Completer<String>();
      await tester.ensureVisible(find.text('Unlock with Fingerprint'));
      await tester.tap(find.text('Unlock with Fingerprint'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SavedBiometricUnlockDialog), findsOneWidget);
      expect(
        platform.calls.where((method) => method == 'readUnlockSecret'),
        hasLength(2),
      );
      await closeFixture(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'password action after core accepted unlock does not open a new password form',
    (tester) async {
      final platform = UnlockPlatform()
        ..keys[vaultPath] = 'saved-password'
        ..pendingRead = Completer<String>();
      final (controller, core, _) = await browserPrompt(
        tester,
        platform,
        controllerFactory: DelayedAcceptController.new,
      );
      final c = controller as DelayedAcceptController;
      platform.pendingRead!.complete('saved-password');
      await tester.pump();
      await c.accepted.future;
      expect(c.vault, isNotNull);
      expect(c.busy, isTrue);
      await tester.tap(find.byKey(const ValueKey('saved-biometric-password')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(passwordField, findsNothing);
      expect(find.byType(SavedBiometricUnlockDialog), findsNothing);
      expect(core.requests, isNot(contains('lock')));
      c.finishAccept.complete();
      await tester.pumpAndSettle();
      expect(c.vault, isNotNull);
      await closeFixture(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );
}
