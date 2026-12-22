import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/ios_vault_paths.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/vault_controller.dart';
import 'biometric_presence_test.dart' show SavedKeyPlatform, vaultPath;
import 'widget_test.dart' show FakeCore, fixture;

class IosPlatform extends SavedKeyPlatform {
  bool enabled = true;
  bool succeeds = true;
  int publishes = 0;
  int settings = 0;
  Completer<bool>? pending;

  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? args]) async {
    switch (method) {
      case 'autofillStatus':
        return {'available': true, 'enabled': enabled} as T;
      case 'publishAutofill':
        publishes++;
        return (pending == null ? succeeds : await pending!.future) as T;
      case 'clearAutofill':
        return true as T;
      case 'configureAutofill':
        settings++;
        enabled = true;
        return true as T;
      default:
        return super.invoke<T>(method, args);
    }
  }
}

Future<VaultController> openVault(
  WidgetTester tester,
  IosPlatform platform, {
  bool biometric = true,
}) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  if (biometric) platform.keys[vaultPath] = 'test';
  final controller = VaultController(core: FakeCore(), platform: platform);
  await tester.pumpWidget(RWPassApp(controller: controller));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Last opened vault'));
  await tester.tap(find.text('Last opened vault'));
  await tester.pumpAndSettle();
  if (!biometric) {
    await tester.enterText(find.byType(TextField).first, 'test');
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
  }
  expect(controller.vault?.path, vaultPath);
  return controller;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'lastPath': vaultPath}));
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  testWidgets('Offer after biometric unlock, defer once per vault', (
    tester,
  ) async {
    final platform = IosPlatform();
    final c = await openVault(tester, platform);
    expect(find.text('Use this vault for AutoFill?'), findsOneWidget);
    expect(platform.publishes, 0);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(c.shouldOfferAutofill, isFalse);
    await c.lock();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Last opened vault'));
    await tester.pumpAndSettle();
    expect(c.vault, isNotNull);
    expect(find.text('Use this vault for AutoFill?'), findsNothing);
    expect(platform.publishes, 0);
    await c.accept({...fixture(), 'path': '/tmp/other.kdbx'});
    expect(c.shouldOfferAutofill, isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'Password unlock requires explicit opt-in and retries a failed publication',
    (tester) async {
      final platform = IosPlatform()..succeeds = false;
      final c = await openVault(tester, platform, biometric: false);
      expect(platform.publishes, 0);
      await tester.tap(find.text('Enable AutoFill'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not set up'), findsOneWidget);
      expect(c.autofill, isFalse);
      expect(c.shouldOfferAutofill, isTrue);
      platform.succeeds = true;
      await tester.tap(find.text('Enable AutoFill'));
      await tester.pumpAndSettle();
      expect(platform.publishes, 2);
      expect(platform.settings, 0);
      expect(c.autofill, isTrue);
      expect(c.preferences!.getString('autofillVault'), vaultPath);
      expect(find.text('Use this vault for AutoFill?'), findsNothing);
      await c.setAutofillEnabled(false);
      expect(c.shouldOfferAutofill, isFalse);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('Opening system settings does not publish', (tester) async {
    final platform = IosPlatform()..enabled = false;
    await openVault(tester, platform);
    await tester.tap(find.text('Open Settings'));
    await tester.pumpAndSettle();
    expect(platform.settings, 1);
    expect(platform.publishes, 0);
    await tester.tap(find.text('Enable AutoFill'));
    await tester.pumpAndSettle();
    expect(platform.publishes, 1);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Lock closes the pending offer and prevents stale navigation', (
    tester,
  ) async {
    final platform = IosPlatform()..pending = Completer<bool>();
    final c = await openVault(tester, platform);
    await tester.tap(find.text('Enable AutoFill'));
    await tester.pump();
    await c.lock();
    await tester.pumpAndSettle();
    platform.pending!.complete(true);
    await tester.pumpAndSettle();
    expect(c.vault, isNull);
    expect(find.text('Last opened vault'), findsOneWidget);
    expect(find.text('Use this vault for AutoFill?'), findsNothing);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'Rebase only existing local vaults and retain the original biometric identifier',
    () async {
      final directory = await Directory.systemTemp.createTemp('rw-ios-');
      addTearDown(() => directory.delete(recursive: true));
      const old =
          '/private/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555/Documents';
      const original = '$old/Imported-123.kdbx';
      final current = '${directory.path}/Imported-123.kdbx';
      await File(current).create();
      SharedPreferences.setMockInitialValues({
        'lastPath': original,
        'autofillVault': original,
        'keyFile:$original': '$old/Key-1.keyx',
        'sftpVaultPath': '$old/missing.kdbx',
      });
      final prefs = await SharedPreferences.getInstance();
      await restoreIosVaultPaths(
        prefs,
        directory,
        hasSavedKey: (id) async => id == original,
      );
      expect(prefs.getString('lastPath'), current);
      expect(prefs.getString('autofillVault'), current);
      expect(prefs.getString('sftpVaultPath'), '$old/missing.kdbx');
      expect(
        prefs.getString('keyFile:$current'),
        '${directory.path}/Key-1.keyx',
      );
      final platform = IosPlatform()..keys[original] = 'test';
      final c = VaultController(core: FakeCore(), platform: platform);
      await c.initialize();
      expect(c.hasSavedUnlockSecret, isTrue);
      await c.deleteSavedUnlockSecret();
      expect(platform.keys, isEmpty);
      c.dispose();
    },
  );

  test(
    'An iOS update preserves a deferred offer and a key saved with the /var alias',
    () async {
      final directory = await Directory.systemTemp.createTemp('rw-ios-');
      addTearDown(() => directory.delete(recursive: true));
      const old =
          '/private/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555/Documents/Imported-2.kdbx';
      final alias = old.substring('/private'.length);
      final current = '${directory.path}/Imported-2.kdbx';
      await File(current).create();
      SharedPreferences.setMockInitialValues({
        'lastPath': old,
        'autofillOffered:$alias': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final probes = <String>[];
      await restoreIosVaultPaths(
        prefs,
        directory,
        hasSavedKey: (id) async {
          probes.add(id);
          return id == alias;
        },
      );
      expect(probes, [old, alias]);
      final platform = IosPlatform()..keys[alias] = 'test';
      final c = VaultController(core: FakeCore(), platform: platform);
      await c.initialize();
      expect(c.hasSavedUnlockSecret, isTrue);
      await c.accept({...fixture(), 'path': current});
      expect(c.shouldOfferAutofill, isFalse);
      expect(platform.publishes, 0);
      c.dispose();
    },
  );
}
