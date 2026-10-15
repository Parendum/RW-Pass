import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'widget_test.dart' show FakeCore;

const vaultPath = '/tmp/personal.kdbx';

class SavedKeyPlatform extends PlatformService {
  final keys = <String, String>{};
  final probes = <String, Completer<bool>>{};
  final calls = <String>[];
  PlatformException? readError;
  PlatformException? probeError;
  Completer<String>? pendingRead;
  bool nullRead = false;
  bool weak = false;

  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? arguments]) async {
    calls.add(method);
    final path = arguments?['vaultId'] as String?;
    Object? value;
    switch (method) {
      case 'biometricStatus':
        value = {'available': true, 'weak': weak, 'label': 'fingerprint'};
      case 'hasUnlockSecret':
        final pending = probes.remove(path);
        if (probeError != null) throw probeError!;
        value = pending == null ? keys.containsKey(path) : await pending.future;
      case 'readUnlockSecret':
        if (readError != null) {
          if (readError!.code == 'unlock_key_missing') keys.remove(path);
          throw readError!;
        }
        value = pendingRead != null
            ? await pendingRead!.future
            : nullRead
            ? null
            : keys[path];
      case 'storeUnlockSecret':
        keys[path!] = arguments!['secret'] as String;
        value = true;
      case 'deleteUnlockSecret':
        keys.remove(path);
        value = true;
    }
    return value as T?;
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'lastPath': vaultPath}));

  for (final saved in [false, true]) {
    testWidgets('Fingerprint visibility follows native saved key: $saved', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final platform = SavedKeyPlatform();
      if (saved) platform.keys[vaultPath] = 'mock-password';
      final controller = VaultController(core: FakeCore(), platform: platform);
      await tester.pumpWidget(RWPassApp(controller: controller));
      await tester.pumpAndSettle();
      final unlock = find.text('Unlock with fingerprint');
      expect(unlock, saved ? findsOneWidget : findsNothing);
      expect(platform.calls, isNot(contains('readUnlockSecret')));
      if (saved) {
        await tester.ensureVisible(find.text('Settings'));
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        final remove = find.text('Remove saved unlock secret');
        await tester.scrollUntilVisible(
          remove,
          200,
          scrollable: find
              .descendant(
                of: find.byType(ListView).first,
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.tap(remove);
        await tester.pumpAndSettle();
        expect(controller.hasSavedUnlockSecret, isFalse);
        expect(remove, findsNothing);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        expect(unlock, findsNothing);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test(
    'External deletion is caught before authentication or core open',
    () async {
      final platform = SavedKeyPlatform()..keys[vaultPath] = 'mock-password';
      final core = FakeCore();
      final c = VaultController(core: core, platform: platform);
      await c.initialize();
      expect(c.canBiometricUnlock, isTrue);
      platform.keys.clear();
      expect(await c.biometricUnlock(), isFalse);
      expect(c.error, contains('No saved unlock key'));
      expect(c.error, contains('Open it with your password'));
      expect(c.hasSavedUnlockSecret, isFalse);
      expect(platform.calls, isNot(contains('readUnlockSecret')));
      expect(core.requests, isNot(contains('open')));
      c.dispose();
    },
  );

  for (final code in [
    'fingerprint_no_match',
    'fingerprint_timeout',
    'fingerprint_busy',
    'fingerprint_unavailable',
    'platform_error',
  ]) {
    test('$code preserves the saved key and never opens the core', () async {
      final platform = SavedKeyPlatform()
        ..keys[vaultPath] = 'mock-password'
        ..readError = PlatformException(code: code, message: 'Native failure');
      final core = FakeCore();
      final c = VaultController(core: core, platform: platform);
      await c.initialize();
      expect(await c.biometricUnlock(), isFalse);
      expect(c.hasSavedUnlockSecret, isTrue);
      expect(c.error, isNot(contains('No saved unlock key')));
      if (code == 'fingerprint_no_match') {
        expect(c.error, contains('Fingerprint not recognized'));
      }
      expect(core.requests, isNot(contains('open')));
      c.dispose();
    });
  }

  for (final typedError in [false, true]) {
    test(
      'Missing read result clears presence (typed error: $typedError)',
      () async {
        final platform = SavedKeyPlatform()..keys[vaultPath] = 'mock-password';
        if (typedError) {
          platform.readError = PlatformException(code: 'unlock_key_missing');
        } else {
          platform.nullRead = true;
        }
        final core = FakeCore();
        final c = VaultController(core: core, platform: platform);
        await c.initialize();
        expect(await c.biometricUnlock(), isFalse);
        expect(c.hasSavedUnlockSecret, isFalse);
        expect(c.error, contains('No saved unlock key'));
        expect(core.requests, isNot(contains('open')));
        c.dispose();
      },
    );
  }

  test(
    'Delayed metadata for an old vault cannot enable the new vault',
    () async {
      final platform = SavedKeyPlatform()..keys[vaultPath] = 'mock-password';
      final c = VaultController(core: FakeCore(), platform: platform);
      await c.initialize();
      final old = Completer<bool>();
      platform.probes[vaultPath] = old;
      final pending = c.refreshUnlockSecretPresence();
      c.lastPath = '/tmp/other.kdbx';
      await Future<void>.delayed(Duration.zero);
      expect(c.hasSavedUnlockSecret, isFalse);
      old.complete(true);
      await pending;
      expect(c.canBiometricUnlock, isFalse);
      c.dispose();
    },
  );

  test(
    'Changing vault during authentication discards the old secret',
    () async {
      final platform = SavedKeyPlatform()
        ..keys[vaultPath] = 'mock-password'
        ..pendingRead = Completer<String>();
      final core = FakeCore();
      final c = VaultController(core: core, platform: platform);
      await c.initialize();
      final unlocking = c.biometricUnlock();
      await Future<void>.delayed(Duration.zero);
      expect(platform.calls, contains('readUnlockSecret'));
      c.lastPath = '/tmp/other.kdbx';
      platform.pendingRead!.complete('old-secret');
      await unlocking;
      expect(c.vault, isNull);
      expect(c.hasSavedUnlockSecret, isFalse);
      expect(core.requests, isNot(contains('open')));
      c.dispose();
    },
  );

  test(
    'Metadata errors do not erase a known saved key or trigger auth',
    () async {
      final platform = SavedKeyPlatform()..keys[vaultPath] = 'mock-password';
      final core = FakeCore();
      final c = VaultController(core: core, platform: platform);
      await c.initialize();
      platform.probeError = PlatformException(
        code: 'platform_error',
        message: 'Key metadata could not be checked.',
      );
      await c.refreshUnlockSecretPresence();
      expect(c.hasSavedUnlockSecret, isTrue);
      expect(await c.biometricUnlock(), isFalse);
      expect(c.error, contains('metadata could not be checked'));
      expect(c.hasSavedUnlockSecret, isTrue);
      expect(platform.calls, isNot(contains('readUnlockSecret')));
      expect(core.requests, isNot(contains('open')));
      c.dispose();
    },
  );

  test(
    'A delayed old-vault error cannot replace the new vault status',
    () async {
      final platform = SavedKeyPlatform()..keys[vaultPath] = 'mock-password';
      final core = FakeCore()..delayed = Completer<dynamic>();
      final c = VaultController(core: core, platform: platform);
      await c.initialize();
      final unlocking = c.biometricUnlock();
      await Future<void>.delayed(Duration.zero);
      expect(core.requests, contains('open'));
      c.lastPath = '/tmp/other.kdbx';
      core.delayed!.completeError(
        const CoreException('Old vault password failed'),
      );
      await unlocking;
      expect(c.error, isNull);
      expect(c.vault, isNull);
      c.dispose();
    },
  );

  test(
    'Stored keys survive lock and weak unlock requires explicit consent',
    () async {
      final platform = SavedKeyPlatform()..weak = true;
      final c = VaultController(core: FakeCore(), platform: platform);
      await c.initialize();
      expect(c.hasSavedUnlockSecret, isFalse);
      c.allowWeak = true;
      expect(
        await c.unlock(vaultPath, 'mock-password', remember: true),
        isTrue,
      );
      expect(c.hasSavedUnlockSecret, isTrue);
      await c.lock();
      expect(c.canBiometricUnlock, isTrue);
      c.allowWeak = false;
      expect(c.hasSavedUnlockSecret, isTrue);
      expect(c.canBiometricUnlock, isFalse);
      expect(await c.biometricUnlock(), isFalse);
      expect(platform.calls, isNot(contains('readUnlockSecret')));
      await c.deleteSavedUnlockSecret();
      expect(c.hasSavedUnlockSecret, isFalse);
      c.dispose();
    },
  );
}
