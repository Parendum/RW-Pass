import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:rw_pass/models.dart';
import 'biometric_presence_test.dart' show SavedKeyPlatform, vaultPath;
import 'widget_test.dart' show FakeCore;

const otherVault = '/tmp/other-saved-vault.kdbx';

// Mirrors the native core's serial worker, including an in-flight open.
class SerialOpenCore extends FakeCore {
  final openStarted = Completer<void>();
  final finishOpen = Completer<void>();
  Future<void> tail = Future<void>.value();
  bool unlocked = false;

  @override
  Future<dynamic> call(String op, [Map<String, dynamic> args = const {}]) {
    final result = tail.then<dynamic>((_) async {
      requests.add(op);
      if (op == 'open') {
        openStarted.complete();
        await finishOpen.future;
        unlocked = true;
        return data;
      }
      if (op == 'status') return {'unlocked': unlocked, 'dirty': false};
      if (op == 'lock') unlocked = false;
      return data;
    });
    tail = result.then<void>((_) {});
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({'lastPath': vaultPath}));

  test('Exact-file metadata cannot borrow the recent vault key', () async {
    final platform = SavedKeyPlatform()..keys[vaultPath] = 'recent-password';
    final c = VaultController(core: FakeCore(), platform: platform);
    await c.initialize();
    expect(await c.unlockSecretPresenceFor(otherVault), isFalse);
    expect(c.lastPath, vaultPath);
    expect(c.hasSavedUnlockSecret, isTrue);
    expect(await c.biometricUnlock(vaultPath: otherVault), isFalse);
    expect(platform.calls, isNot(contains('readUnlockSecret')));
    c.dispose();
  });

  test('Explicit saved vault unlock uses its own key and key file', () async {
    SharedPreferences.setMockInitialValues({
      'lastPath': vaultPath,
      'keyFile:$otherVault': '/tmp/other.keyx',
    });
    final platform = SavedKeyPlatform()
      ..keys[vaultPath] = 'recent-password'
      ..keys[otherVault] = 'other-password';
    final core = FakeCore()..data['path'] = otherVault;
    final c = VaultController(core: core, platform: platform);
    await c.initialize();
    expect(await c.unlockSecretPresenceFor(otherVault), isTrue);
    expect(c.lastPath, vaultPath);
    expect(await c.biometricUnlock(vaultPath: otherVault), isTrue);
    final open = core.arguments[core.requests.indexOf('open')];
    expect(open['path'], otherVault);
    expect(open['password'], 'other-password');
    expect(open['key_file_path'], '/tmp/other.keyx');
    expect(c.lastPath, otherVault);
    expect(platform.calls, isNot(contains('storeUnlockSecret')));
    await c.cancelBiometricUnlock();
    expect(c.vault, isNotNull);
    c.dispose();
  });

  test('Cancelling scan ignores late success and releases busy', () async {
    final platform = SavedKeyPlatform()
      ..keys[vaultPath] = 'password'
      ..pendingRead = Completer<String>();
    final core = FakeCore();
    final c = VaultController(core: core, platform: platform);
    await c.initialize();
    final result = c.biometricUnlock();
    await Future<void>.delayed(Duration.zero);
    expect(platform.calls, contains('readUnlockSecret'));
    await c.cancelBiometricUnlock();
    expect(await result, isFalse);
    expect(c.busy, isFalse);
    expect(c.hasSavedUnlockSecret, isTrue);
    platform.pendingRead!.complete('late-password');
    await Future<void>.delayed(Duration.zero);
    expect(c.vault, isNull);
    expect(core.requests, isNot(contains('open')));
    expect(platform.calls, contains('cancelBiometricOperation'));
    c.dispose();
  });

  test('Cancelling during metadata never starts the scanner', () async {
    final platform = SavedKeyPlatform()..keys[vaultPath] = 'password';
    final c = VaultController(core: FakeCore(), platform: platform);
    await c.initialize();
    final probe = Completer<bool>();
    platform.probes[vaultPath] = probe;
    final result = c.biometricUnlock();
    await c.cancelBiometricUnlock();
    probe.complete(true);
    expect(await result, isFalse);
    expect(platform.calls, isNot(contains('readUnlockSecret')));
    expect(c.vault, isNull);
    expect(c.busy, isFalse);
    c.dispose();
  });

  test('Late cancelled probe cannot cancel or clear a newer scan', () async {
    final platform = SavedKeyPlatform()..keys[vaultPath] = 'password';
    final c = VaultController(core: FakeCore(), platform: platform);
    await c.initialize();
    final probe = Completer<bool>();
    platform.probes[vaultPath] = probe;
    final old = c.biometricUnlock();
    await c.cancelBiometricUnlock();
    platform.pendingRead = Completer<String>();
    final next = c.biometricUnlock();
    await Future<void>.delayed(Duration.zero);
    probe.complete(true);
    expect(await old, isFalse);
    expect(c.busy, isTrue);
    expect(
      platform.calls.where((call) => call == 'cancelBiometricOperation'),
      isEmpty,
    );
    await c.cancelBiometricUnlock();
    expect(await next, isFalse);
    expect(c.busy, isFalse);
    platform.pendingRead!.complete('late-secret');
    c.dispose();
  });

  test(
    'Resume metadata refresh cannot invalidate an exact-file unlock probe',
    () async {
      final platform = SavedKeyPlatform()..keys[vaultPath] = 'password';
      final c = VaultController(core: FakeCore(), platform: platform);
      await c.initialize();
      final probe = Completer<bool>();
      platform.probes[vaultPath] = probe;
      final result = c.biometricUnlock();
      await c.refreshUnlockSecretPresence();
      probe.complete(true);
      expect(await result, isTrue);
      expect(c.vault, isNotNull);
      c.dispose();
    },
  );

  test(
    'Cancelling a scan for another file preserves the already open vault',
    () async {
      final platform = SavedKeyPlatform()
        ..keys[otherVault] = 'other-password'
        ..pendingRead = Completer<String>();
      final core = FakeCore();
      final c = VaultController(core: core, platform: platform);
      await c.initialize();
      final original = Vault(core.data);
      c.vault = original;
      final result = c.biometricUnlock(vaultPath: otherVault);
      await Future<void>.delayed(Duration.zero);
      await c.cancelBiometricUnlock();
      expect(await result, isFalse);
      platform.pendingRead!.complete('late-secret');
      await Future<void>.delayed(Duration.zero);
      expect(c.vault, same(original));
      expect(core.requests, isNot(contains('lock')));
      expect(core.requests, isNot(contains('open')));
      expect(c.busy, isFalse);
      c.dispose();
    },
  );

  test('Cancel waits for core open to lock before password fallback', () async {
    final platform = SavedKeyPlatform()..keys[vaultPath] = 'password';
    final core = SerialOpenCore();
    final c = VaultController(core: core, platform: platform);
    await c.initialize();
    final result = c.biometricUnlock();
    await core.openStarted.future;
    final cancel = c.cancelBiometricUnlock();
    expect(c.vault, isNull);
    core.finishOpen.complete();
    await cancel;
    expect(await result, isFalse);
    expect(core.unlocked, isFalse);
    expect(core.requests, containsAllInOrder(['open', 'status', 'lock']));
    expect(c.vault, isNull);
    expect(c.busy, isFalse);
    c.dispose();
  });

  test(
    'Changing selection during a successful open discards and locks it',
    () async {
      final platform = SavedKeyPlatform()..keys[vaultPath] = 'password';
      final core = SerialOpenCore();
      final c = VaultController(core: core, platform: platform);
      await c.initialize();
      final result = c.biometricUnlock();
      await core.openStarted.future;
      c.lastPath = otherVault;
      core.finishOpen.complete();
      expect(await result, isFalse);
      expect(core.unlocked, isFalse);
      expect(c.vault, isNull);
      expect(c.lastPath, otherVault);
      expect(c.busy, isFalse);
      c.dispose();
    },
  );
}
