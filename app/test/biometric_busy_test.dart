import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/vault_controller.dart';
import 'biometric_presence_test.dart' show SavedKeyPlatform, vaultPath;
import 'widget_test.dart' show FakeCore;

class PendingStorePlatform extends SavedKeyPlatform {
  final stores = <Completer<bool>>[];
  int cancellations = 0;

  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? arguments]) async {
    if (method == 'storeUnlockSecret') {
      calls.add(method);
      return await stores.removeAt(0).future as T?;
    }
    if (method == 'cancelBiometricOperation') {
      cancellations++;
      return true as T;
    }
    return super.invoke<T>(method, arguments);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'Hung setup times out while leaving the password-opened vault usable',
    () async {
      final pending = Completer<bool>();
      final platform = PendingStorePlatform()..stores.add(pending);
      final c = VaultController(
        core: FakeCore(),
        platform: platform,
        biometricTimeout: const Duration(milliseconds: 20),
      );
      await c.initialize();
      expect(
        await c.unlock(vaultPath, 'mock-password', remember: true),
        isTrue,
      );
      expect(c.vault, isNotNull);
      expect(c.busy, isFalse);
      expect(c.biometricSetupPending, isFalse);
      expect(c.error, contains('Vault opened.'));
      expect(c.error, contains('timed out'));
      expect(platform.cancellations, 1);
      final warning = c.error;
      pending.complete(true);
      await Future<void>.delayed(Duration.zero);
      expect(c.error, warning);
      expect(c.busy, isFalse);
      c.dispose();
    },
  );

  test(
    'Lock abandons hung setup and password reopen ignores its late error',
    () async {
      final pending = Completer<bool>();
      final platform = PendingStorePlatform()..stores.add(pending);
      final c = VaultController(core: FakeCore(), platform: platform);
      await c.initialize();
      final opening = c.unlock(vaultPath, 'mock-password', remember: true);
      await Future<void>.delayed(Duration.zero);
      expect(c.biometricSetupPending, isTrue);
      await c.lock();
      expect(c.busy, isFalse);
      expect(c.vault, isNull);
      expect(await opening, isFalse);
      expect(await c.unlock(vaultPath, 'mock-password'), isTrue);
      expect(c.error, isNull);
      pending.completeError(
        PlatformException(code: 'platform_error', message: 'Old error'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(c.vault, isNotNull);
      expect(c.error, isNull);
      expect(c.busy, isFalse);
      c.dispose();
    },
  );

  test(
    'An abandoned run cannot clear newer busy or replace its error',
    () async {
      final c = VaultController(
        core: FakeCore(),
        platform: PendingStorePlatform(),
      );
      await c.initialize();
      final old = Completer<void>();
      final first = c.run(() => old.future);
      await c.lock();
      final current = Completer<void>();
      final second = c.run(() => current.future);
      old.completeError(const CoreException('Obsolete error'));
      expect(await first, isFalse);
      expect(c.busy, isTrue);
      expect(c.error, isNull);
      current.completeError(const CoreException('Current error'));
      expect(await second, isFalse);
      expect(c.busy, isFalse);
      expect(c.error, 'Current error');
      c.dispose();
    },
  );

  testWidgets('An old setup deadline cannot cancel a newer setup', (
    tester,
  ) async {
    final old = Completer<bool>();
    final newer = Completer<bool>();
    final platform = PendingStorePlatform()..stores.addAll([old, newer]);
    final c = VaultController(
      core: FakeCore(),
      platform: platform,
      biometricTimeout: const Duration(seconds: 1),
    );
    await c.initialize();
    final first = c.unlock(vaultPath, 'mock-password', remember: true);
    await tester.pump();
    expect(c.biometricSetupPending, isTrue);
    await c.lock();
    expect(await first, isFalse);
    await tester.pump(const Duration(milliseconds: 500));
    final second = c.unlock(vaultPath, 'mock-password', remember: true);
    await tester.pump();
    expect(c.biometricSetupPending, isTrue);
    await tester.pump(const Duration(milliseconds: 600));
    expect(platform.cancellations, 1);
    expect(c.busy, isTrue);
    expect(c.biometricSetupPending, isTrue);
    old.complete(true);
    await tester.pump();
    expect(c.busy, isTrue);
    c.cancelBiometricSetup();
    expect(await second, isFalse);
    newer.complete(true);
    await tester.pump();
    expect(c.busy, isFalse);
    expect(c.error, isNull);
    c.dispose();
  });

  testWidgets('Setup displays a cancellable status and keeps the vault open', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pending = Completer<bool>();
    final platform = PendingStorePlatform()..stores.add(pending);
    final c = VaultController(core: FakeCore(), platform: platform);
    await tester.pumpWidget(RWPassApp(controller: c));
    await tester.pumpAndSettle();
    final opening = c.unlock(vaultPath, 'mock-password', remember: true);
    await tester.pump();
    expect(
      find.text('Touch your fingerprint reader to enable fingerprint unlock…'),
      findsOneWidget,
    );
    expect(find.text('Cancel setup'), findsOneWidget);
    await tester.tap(find.text('Cancel setup'));
    await tester.pumpAndSettle();
    expect(await opening, isFalse);
    expect(c.vault, isNotNull);
    expect(c.busy, isFalse);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Cancel setup'), findsNothing);
    pending.complete(false);
    await tester.pump();
    expect(c.error, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
