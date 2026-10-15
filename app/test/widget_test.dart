import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/models.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';

Map<String, dynamic> fixture({bool long = false}) => {
  'name': 'Personal vault',
  'path': '/tmp/personal.kdbx',
  'groups': [
    {'id': 'work', 'name': 'Work'},
  ],
  'entries': [
    {
      'id': 'one',
      'title': long ? 'Very long account title ${'x' * 200}' : 'Email',
      'username': 'person@example.com',
      'password': 'private-password',
      'url': 'https://example.com/${'a' * 300}',
      'notes': 'A private note',
      'group_id': 'work',
    },
  ],
};

class FakeCore implements VaultCore {
  final requests = <String>[];
  final arguments = <Map<String, dynamic>>[];
  Map<String, dynamic> data = fixture();
  Completer<dynamic>? delayed;
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    requests.add(op);
    arguments.add(Map<String, dynamic>.from(args));
    if (op == 'open' && delayed != null) return delayed!.future;
    if (op == 'status') return {'unlocked': true, 'dirty': false};
    if (op == 'lock') return null;
    if (op == 'generate') return {'password': 'Generated!Strong8'};
    if (op == 'upsert_entry') {
      final entry = Map<String, dynamic>.from(args['entry']);
      entry['id'] ??= 'two';
      final entries = List<Map<String, dynamic>>.from(data['entries']);
      entries.removeWhere((e) => e['id'] == entry['id']);
      entries.add(entry);
      data = {...data, 'entries': entries};
    }
    return data;
  }

  @override
  void dispose() {}
}

class EmptyBiometricPlatform extends PlatformService {
  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? arguments]) async {
    if (method == 'readUnlockSecret') return '' as T;
    if (method == 'hasUnlockSecret') return true as T;
    if (method == 'biometricStatus') {
      return {'available': true} as T;
    }
    return null;
  }
}

class AutofillPlatform extends PlatformService {
  Completer<bool>? publication;
  Future<bool> Function()? configure;
  bool clearSucceeded = true;

  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? arguments]) async {
    final Object? value;
    switch (method) {
      case 'autofillStatus':
        value = {'available': true};
      case 'publishAutofill':
        value = publication == null ? true : await publication!.future;
      case 'configureAutofill':
        value = configure == null ? true : await configure!();
      case 'clearAutofill':
        value = clearSucceeded;
      default:
        value = null;
    }
    return value as T?;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // Layout tests have no native plugin. Answer probes explicitly instead of
    // leaving real method-channel futures pending in the fake timer zone.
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
  test('Decodes errors without exposing response secrets', () {
    expect(decodeCoreResponse('{"ok":true,"data":{"unlocked":true}}'), {
      'unlocked': true,
    });
    expect(
      () => decodeCoreResponse(
        '{"ok":false,"code":"wrong_password","error":"Invalid credentials"}',
      ),
      throwsA(
        isA<CoreException>().having((e) => e.code, 'code', 'wrong_password'),
      ),
    );
  });
  test('Search matches useful entry fields, never passwords', () {
    final entry = VaultEntry(
      Map<String, dynamic>.from(fixture()['entries'][0]),
    );
    expect(entry.matches('PERSON@'), isTrue);
    expect(entry.matches('private note'), isTrue);
    expect(entry.matches('private-password'), isFalse);
  });
  test('Lock invalidates an unlock already in flight', () async {
    final core = FakeCore()..delayed = Completer<dynamic>();
    final c = VaultController(core: core);
    await c.initialize();
    final opening = c.unlock('/tmp/test.kdbx', 'secret');
    await Future<void>.delayed(Duration.zero);
    final locking = c.lock();
    core.delayed!.complete(fixture());
    await opening;
    await locking;
    expect(c.vault, isNull);
    expect(core.requests, contains('lock'));
    c.dispose();
  });
  test(
    'Autofill keeps its vault association when authentication outlasts lock',
    () async {
      final platform = AutofillPlatform()..publication = Completer<bool>();
      final c = VaultController(core: FakeCore(), platform: platform);
      await c.initialize();
      await c.accept(fixture());
      final enabling = c.setAutofillEnabled(true);
      await c.lock();
      platform.publication!.complete(true);
      await enabling;
      expect(c.vault, isNull);
      expect(c.preferences!.getBool('autofill'), isTrue);
      expect(c.preferences!.getString('autofillVault'), fixture()['path']);
      await c.accept(fixture());
      expect(c.autofill, isTrue);
      await c.accept({...fixture(), 'path': '/tmp/another-vault.kdbx'});
      expect(c.autofill, isFalse);
      await c.saveSettings();
      expect(c.preferences!.getBool('autofill'), isTrue);
      expect(c.preferences!.getString('autofillVault'), fixture()['path']);
      await c.accept(fixture());
      platform.clearSucceeded = false;
      await expectLater(
        c.setAutofillEnabled(false),
        throwsA(isA<CoreException>()),
      );
      expect(c.autofill, isTrue);
      expect(c.preferences!.getBool('autofill'), isTrue);
      platform.clearSucceeded = true;
      await c.setAutofillEnabled(false);
      expect(c.preferences!.getBool('autofill'), isFalse);
      expect(c.preferences!.getString('autofillVault'), isNull);
      c.dispose();
    },
  );
  testWidgets(
    'Autofill settings survive locking while opening system settings',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final platform = AutofillPlatform();
      final c = VaultController(core: FakeCore(), platform: platform);
      final configuration = Completer<bool>();
      var configured = false;
      platform.configure = () async {
        configured = true;
        expect(c.preferences!.getBool('autofill'), isTrue);
        expect(c.preferences!.getString('autofillVault'), fixture()['path']);
        await c.lock();
        return configuration.future;
      };
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      await c.accept(fixture());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Autofill'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Publish this vault to system autofill'));
      await tester.pumpAndSettle();
      expect(configured, isTrue);
      expect(c.vault, isNull);
      expect(find.text('Publish this vault to system autofill'), findsNothing);
      configuration.complete(true);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(c.preferences!.getBool('autofill'), isTrue);
      expect(c.preferences!.getString('autofillVault'), fixture()['path']);
    },
  );
  test(
    'Lock forgets SFTP passwords and retains public connection metadata',
    () async {
      final c = VaultController(core: FakeCore());
      await c.initialize();
      c.sftp = {
        'host': 'server.example',
        'password': 'ssh-secret',
        'private_key_passphrase': 'key-secret',
        'host_key_sha256': 'SHA256:verified',
      };
      await c.saveSettings();
      expect(c.preferences!.getString('sftp'), isNot(contains('ssh-secret')));
      expect(c.preferences!.getString('sftp'), isNot(contains('key-secret')));
      await c.lock();
      expect(c.sftp.containsKey('password'), isFalse);
      expect(c.sftp.containsKey('private_key_passphrase'), isFalse);
      expect(c.sftp['host'], 'server.example');
      c.dispose();
    },
  );
  testWidgets('Clipboard clears only the value RW Pass copied', (tester) async {
    String clipboard = '';
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = call.arguments['text'];
        }
        if (call.method == 'Clipboard.getData') return {'text': clipboard};
        return null;
      },
    );
    final c = VaultController(core: FakeCore());
    await c.copy('password');
    clipboard = 'user copied another value';
    await c.clearClipboard();
    expect(clipboard, 'user copied another value');
    await c.copy('password');
    await c.clearClipboard();
    expect(clipboard, '');
    c.dispose();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
  });
  test(
    'Key-file-only manual unlock omits password from the composite key',
    () async {
      final core = FakeCore();
      final c = VaultController(core: core);
      await c.initialize();
      expect(
        await c.unlock('/tmp/key-only.kdbx', '', keyFilePath: '/tmp/key.keyx'),
        isTrue,
      );
      final args = core.arguments[core.requests.indexOf('open')];
      expect(args.containsKey('password'), isFalse);
      expect(args['key_file_path'], '/tmp/key.keyx');
      c.dispose();
    },
  );
  test(
    'Key-file-only biometric unlock omits an empty saved password',
    () async {
      SharedPreferences.setMockInitialValues({
        'lastPath': '/tmp/key-only.kdbx',
        'keyFile:/tmp/key-only.kdbx': '/tmp/key.keyx',
      });
      final core = FakeCore();
      final c = VaultController(core: core, platform: EmptyBiometricPlatform());
      await c.initialize();
      expect(await c.biometricUnlock(), isTrue);
      final args = core.arguments[core.requests.indexOf('open')];
      expect(args.containsKey('password'), isFalse);
      expect(args['key_file_path'], '/tmp/key.keyx');
      c.dispose();
    },
  );
  for (final height in [667.0, 844.0]) {
    testWidgets('Empty vault and entry editor fit keyboard at 390x$height', (
      tester,
    ) async {
      tester.view.physicalSize = Size(390, height);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      final core = FakeCore()
        ..data = {...fixture(), 'entries': <Map<String, dynamic>>[]};
      final c = VaultController(core: core);
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      await c.accept(core.data);
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.enterText(
        find.widgetWithText(TextField, 'Title'),
        'Keyboard login',
      );
      await tester.ensureVisible(find.text('Save entry'));
      await tester.tap(find.text('Save entry'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(c.vault!.entries.single.title, 'Keyboard login');
      c.search('no matching entries');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('No matching entries'), findsOneWidget);
    });
  }
  for (final size in [const Size(390, 844), const Size(1200, 800)]) {
    testWidgets('Welcome fits $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = VaultController(core: FakeCore());
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      expect(find.text('Create a new vault'), findsOneWidget);
      expect(find.text('Open or import a .kdbx file'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
    testWidgets('Vault edit and lock workflow fits $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final core = FakeCore()..data = fixture(long: true);
      final c = VaultController(core: core);
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      await c.accept(core.data);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text(core.data['entries'][0]['title']));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (size.width < 650) {
        await tester.tap(find.byTooltip('Back to entries'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Sync'));
      await tester.pumpAndSettle();
      expect(find.text('Server host'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.tap(
        size.width < 650 ? find.text('Add') : find.byTooltip('New entry'),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Title'),
        'New login',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Username or email'),
        'new@example.com',
      );
      await tester.tap(find.text('Save entry'));
      await tester.pumpAndSettle();
      expect(core.requests, contains('upsert_entry'));
      expect(core.requests, contains('save'));
      expect(find.text('New login'), findsWidgets);
      await tester.tap(
        size.width < 650
            ? find.text('New login')
            : find.byKey(const ValueKey('entry-two')),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        size.width < 650
            ? find.text('LOGIN DETAILS')
            : find.byKey(const ValueKey('desktop-properties')),
        findsOneWidget,
      );
      expect(find.text('private-password'), findsNothing);
      await tester.tap(find.byTooltip('Lock vault'));
      await tester.pumpAndSettle();
      expect(c.vault, isNull);
      expect(find.text('Create a new vault'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
