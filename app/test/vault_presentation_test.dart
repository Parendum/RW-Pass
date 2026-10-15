import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/models.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:rw_pass/vault_icon.dart';
import 'widget_test.dart' show FakeCore, fixture;

const png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=';
const connection = {
  'host': 'example.test',
  'port': 22,
  'username': 'test',
  'remote_path': '/vault.kdbx',
  'host_key_sha256': 'SHA256:test',
};
Map<String, dynamic> artwork() => {
  ...fixture(),
  'custom_icons': {'image': png},
  'groups': [
    {'id': 'work', 'name': 'Work', 'custom_icon_uuid': 'image'},
  ],
  'entries': [
    {...fixture()['entries'][0], 'custom_icon_uuid': 'image', 'icon_id': 19},
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, (call) async {
          if (call.method == 'hasUnlockSecret') return false;
          if (call.method.endsWith('Status')) return {'available': false};
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, null);
  });
  test('Saved artwork is decoded once and shared by entries and groups', () {
    final vault = Vault(artwork());
    expect(vault.entries.single.customIcon, base64Decode(png));
    expect(
      identical(
        vault.entries.single.customIcon,
        vault.groups.single.customIcon,
      ),
      isTrue,
    );
    expect(vault.entries.single.iconId, 19);
    expect(vault.entries.single.customIconUuid, 'image');
    final malformed = Vault({
      ...artwork(),
      'custom_icons': {'image': 'invalid!'},
    });
    expect(malformed.entries.single.customIcon, isNull);
  });
  testWidgets('Saved icons render in desktop and mobile rows and details', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // Count saved KeePass artwork independently of app branding images.
    final artworkImages = find.descendant(
      of: find.byType(VaultIcon),
      matching: find.byType(Image),
    );
    final c = VaultController(core: FakeCore());
    await tester.pumpWidget(RWPassApp(controller: c));
    await tester.pumpAndSettle();
    await c.accept(artwork());
    await tester.pumpAndSettle();
    expect(artworkImages, findsNWidgets(2)); // Group and entry.
    expect(
      find.byIcon(Icons.email_outlined),
      findsNothing,
    ); // Custom image wins.
    await tester.tap(find.text('Email'));
    await tester.pumpAndSettle();
    expect(artworkImages, findsNWidgets(3)); // Detail uses same artwork.
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(artworkImages, findsOneWidget);
    await tester.tap(find.byTooltip('Back to entries'));
    await tester.pumpAndSettle();
    expect(artworkImages, findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('Unreadable image falls back to saved built-in choice', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: VaultIcon(iconId: 19, customIcon: Uint8List.fromList([0, 1, 2])),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.email_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(keepassIcon(48), Icons.folder_outlined);
    expect(keepassIcon(999), Icons.key_rounded);
    expect(keepassIcon(null, group: true), Icons.folder_outlined);
  });
  testWidgets(
    'Local status has no sync button even with another vault connection',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final core = FakeCore();
      final c = VaultController(core: core);
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      c.configureSftp(connection, cachePath: '/tmp/another.kdbx');
      await c.accept(fixture());
      await tester.pumpAndSettle();
      expect(find.text('Local vault'), findsOneWidget);
      expect(find.byIcon(Icons.sync_rounded), findsNothing);
      expect(
        find.ancestor(
          of: find.text('Local vault'),
          matching: find.byType(TextButton),
        ),
        findsNothing,
      );
      await tester.tap(find.text('Local vault'));
      await tester.pumpAndSettle();
      expect(core.requests, isNot(contains('sync')));
      expect(c.error, isNull);
      c.configureSftp(connection, cachePath: c.vault!.path);
      await c.saveSettings();
      await tester.pumpAndSettle();
      expect(find.text('Local vault'), findsNothing);
      expect(find.byTooltip('Synchronize vault'), findsOneWidget);
      await tester.tap(find.byTooltip('Synchronize vault'));
      await tester.pumpAndSettle();
      expect(core.requests, contains('sync'));
    },
  );
  test(
    'SFTP sync requires explicit per-vault association and keeps it after restart',
    () async {
      final core = FakeCore();
      final c = VaultController(core: core);
      await c.initialize();
      await c.accept(fixture());
      c.configureSftp(connection);
      expect(await c.synchronize(), isFalse);
      expect(c.error, contains('stored locally'));
      expect(core.requests, isNot(contains('save')));
      expect(core.requests, isNot(contains('sync')));
      c.configureSftp(connection, cachePath: c.vault!.path);
      await c.saveSettings();
      expect(c.hasSftpConnection, isTrue);
      final restored = VaultController(core: FakeCore());
      await restored.initialize();
      await restored.accept(fixture());
      expect(restored.hasSftpConnection, isTrue);
      await restored.accept({...fixture(), 'path': '/tmp/local.kdbx'});
      expect(restored.hasSftpConnection, isFalse);
      restored.configureSftp({...connection, 'remote_path': '/other.kdbx'});
      expect(restored.sftpVaultPath, isNull);
      await restored.saveSettings();
      expect(restored.preferences!.getString('sftpVaultPath'), isNull);
      restored.dispose();
      c.dispose();
    },
  );
}
