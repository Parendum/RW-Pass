import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/models.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/sftp_auth.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

const publicLine =
    'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFixturePublicKeyOnly rw-pass-device';
const publicKey = {
  'public_key': publicLine,
  'fingerprint': 'SHA256:disposable-device-key',
};
const endpoint = <String, dynamic>{
  'host': 'vault.example.invalid',
  'port': 22,
  'username': 'alice',
  'remote_path': '/srv/vault.kdbx',
  'host_key_sha256': 'SHA256:trusted-server',
};

class SftpTestCore implements VaultCore {
  final calls = <(String, Map<String, dynamic>)>[];
  Future<dynamic> Function()? keyResponse;
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    calls.add((op, jsonDecode(jsonEncode(args)) as Map<String, dynamic>));
    if (op == 'sftp_key_ensure') {
      return keyResponse == null ? publicKey : keyResponse!();
    }
    if (op == 'sftp_download') {
      return {'cache_path': args['cache_path'], 'state': 'downloaded'};
    }
    if (op == 'sync') {
      return {
        'state': 'synced',
        'vault': {
          'path': args['cache_path'],
          'name': 'Disposable cache',
          'entries': [],
          'groups': [],
        },
      };
    }
    return null;
  }

  @override
  void dispose() {}
}

class SftpNoNative extends PlatformService {
  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? args]) async =>
      (method.endsWith('Status') ? {'available': false} : false) as T?;
}

class SftpUiController extends VaultController {
  SftpUiController(SftpTestCore core)
    : super(core: core, platform: SftpNoNative());
  @override
  Future<Map<String, dynamic>> ensureManagedSftpKey() async =>
      Map<String, dynamic>.from(await core.call('sftp_key_ensure'));
}

Future<SftpUiController> openSftpSettings(
  WidgetTester tester, {
  SftpTestCore? core,
  Map<String, dynamic> config = endpoint,
  Size size = const Size(1200, 800),
}) async {
  SharedPreferences.setMockInitialValues({'sftp': jsonEncode(config)});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final c = SftpUiController(core ?? SftpTestCore());
  await tester.pumpWidget(RWPassApp(controller: c));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Settings'));
  await tester.tap(find.text('Settings'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Sync'));
  await tester.pumpAndSettle();
  return c;
}

Future<void> chooseAuth(
  WidgetTester tester,
  SftpAuthMethod method, {
  bool pending = false,
}) async {
  final selector = find.byKey(const ValueKey('sftp-auth-method'));
  await tester.ensureVisible(selector);
  await tester.tap(selector);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.text(method.label).last);
  await tester.pump(const Duration(milliseconds: 300));
  if (!pending) await tester.pumpAndSettle();
}

Future<void> scrollToPublicKey(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    find.text('Copy public key'),
    120,
    scrollable: find
        .descendant(
          of: find.byKey(const ValueKey('sftp-settings-scroll')),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'legacy authentication migrates and explicit unknown methods fail closed',
    () {
      expect(SftpAuthMethod.fromConfig({}), SftpAuthMethod.password);
      expect(
        SftpAuthMethod.fromConfig({
          'auth_method': null,
          'private_key_path': '/ssh/key',
        }),
        SftpAuthMethod.privateKey,
      );
      expect(
        SftpAuthMethod.fromConfig({'private_key_path': '  '}),
        SftpAuthMethod.password,
      );
      expect(
        () => SftpAuthMethod.fromConfig({
          'auth_method': 'future-mode',
          'private_key_path': '/ssh/key',
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'selected authentication excludes every inactive credential and runtime path',
    () {
      final all = {
        ...endpoint,
        'password': 'SESSION_PASSWORD',
        'private_key_path': '/external/key',
        'private_key_passphrase': 'SESSION_PASSPHRASE',
        'managed_key_directory': '/OLD_SANDBOX/ssh',
        'private_key': 'NEVER_PERSIST',
      };
      expect(sftpConfiguration({...all, 'auth_method': 'password'}), {
        ...endpoint,
        'auth_method': 'password',
        'password': 'SESSION_PASSWORD',
      });
      expect(sftpConfiguration({...all, 'auth_method': 'private_key'}), {
        ...endpoint,
        'auth_method': 'private_key',
        'private_key_path': '/external/key',
        'private_key_passphrase': 'SESSION_PASSPHRASE',
      });
      expect(sftpConfiguration({...all, 'auth_method': 'managed_key'}), {
        ...endpoint,
        'auth_method': 'managed_key',
      });
      for (final method in SftpAuthMethod.values) {
        final saved = sftpConfiguration({
          ...all,
          'auth_method': method.id,
        }, includeSecrets: false);
        expect(saved.toString(), isNot(contains('SESSION')));
        expect(saved.toString(), isNot(contains('OLD_SANDBOX')));
        expect(saved.toString(), isNot(contains('NEVER_PERSIST')));
      }
    },
  );

  test(
    'initialize tolerates damaged SFTP preferences and migrates external keys',
    () async {
      for (final value in [
        true,
        '{broken',
        jsonEncode({'auth_method': 'future-mode'}),
      ]) {
        SharedPreferences.setMockInitialValues({'sftp': value});
        final c = VaultController(
          core: SftpTestCore(),
          platform: SftpNoNative(),
        );
        await c.initialize();
        expect(c.sftp, isEmpty);
        c.dispose();
      }
      SharedPreferences.setMockInitialValues({
        'sftp': jsonEncode({
          ...endpoint,
          'private_key_path': '/external/key',
          'private_key_passphrase': 'old-secret',
          'managed_key_directory': '/old/sandbox',
        }),
      });
      final c = VaultController(core: SftpTestCore(), platform: SftpNoNative());
      await c.initialize();
      expect(c.sftp['auth_method'], 'private_key');
      expect(c.sftp.containsKey('private_key_passphrase'), isFalse);
      await c.saveSettings();
      expect(jsonDecode(c.preferences!.getString('sftp')!), {
        ...endpoint,
        'auth_method': 'private_key',
        'private_key_path': '/external/key',
      });
      c.dispose();
    },
  );

  test(
    'managed key ensure resolves support directory each time and exposes only public fields',
    () async {
      final temp = await Directory.systemTemp.createTemp('rw-pass-key-bridge-');
      addTearDown(() => temp.delete(recursive: true));
      var support = Directory('${temp.path}/first-support');
      final core = SftpTestCore()
        ..keyResponse = () async => {
          ...publicKey,
          'private_key': 'MUST_NOT_ESCAPE',
          'path': 'MUST_NOT_ESCAPE',
        };
      final c = VaultController(
        core: core,
        platform: SftpNoNative(),
        applicationSupportDirectory: () async => support,
      );
      await c.initialize();
      expect(await c.ensureManagedSftpKey(), publicKey);
      expect(await support.exists(), isTrue);
      expect(core.calls.single.$2['directory'], '${support.path}/ssh');
      support = Directory('${temp.path}/relocated-support');
      c.configureSftp({
        ...endpoint,
        'auth_method': 'managed_key',
        'managed_key_directory': '/stale',
        'password': 'secret',
      });
      final runtime = await c.resolveSftpConfig();
      expect(runtime['managed_key_directory'], '${support.path}/ssh');
      expect(runtime.containsKey('password'), isFalse);
      await c.saveSettings();
      expect(jsonDecode(c.preferences!.getString('sftp')!), {
        ...endpoint,
        'auth_method': 'managed_key',
      });
      expect(c.sftp.containsKey('managed_key_directory'), isFalse);
      c.dispose();
    },
  );

  test(
    'download and sync use the same selected runtime managed configuration',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'rw-pass-sftp-runtime-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final core = SftpTestCore();
      final c = VaultController(
        core: core,
        platform: SftpNoNative(),
        applicationSupportDirectory: () async => temp,
      );
      await c.initialize();
      final config = {
        ...endpoint,
        'auth_method': 'managed_key',
        'password': 'unused',
        'private_key_path': '/unused',
      };
      final cache = '${temp.path}/cache.kdbx';
      await c.downloadSftp(config, cachePath: cache);
      c.vault = Vault({
        'name': 'Cache',
        'path': cache,
        'entries': [],
        'groups': [],
      });
      c.configureSftp(config, cachePath: cache);
      expect(await c.synchronize(), isTrue);
      for (final call in core.calls.where(
        (call) => ['sync', 'sftp_download'].contains(call.$1),
      )) {
        expect(call.$2['config'], {
          ...endpoint,
          'auth_method': 'managed_key',
          'managed_key_directory': '${temp.path}/ssh',
        });
      }
      expect(core.calls.where((call) => call.$1 == 'sftp_key_ensure'), isEmpty);
      c.dispose();
    },
  );

  test(
    'managed key setup has a bounded wait and rejects nonpublic service results',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'rw-pass-key-timeout-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final pending = Completer<dynamic>();
      final core = SftpTestCore()..keyResponse = () => pending.future;
      final c = VaultController(
        core: core,
        applicationSupportDirectory: () async => temp,
        sftpKeyTimeout: const Duration(milliseconds: 20),
      );
      await expectLater(
        c.ensureManagedSftpKey(),
        throwsA(
          isA<CoreException>().having(
            (error) => error.message,
            'message',
            contains('timed out'),
          ),
        ),
      );
      pending.complete(publicKey);
      core.keyResponse = () async => {
        'public_key': 'PRIVATE KEY DATA',
        'fingerprint': 'SHA256:bad',
      };
      await expectLater(
        c.ensureManagedSftpKey(),
        throwsA(isA<CoreException>()),
      );
      c.dispose();
    },
  );

  testWidgets(
    'authentication selector shows only selected inputs and copies exact public line',
    (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          if (call.method == 'Clipboard.getData') return {'text': copied};
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final core = SftpTestCore();
      final c = await openSftpSettings(tester, core: core);
      expect(find.widgetWithText(TextField, 'SSH password'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Private key path'), findsNothing);
      await chooseAuth(tester, SftpAuthMethod.privateKey);
      expect(
        find.widgetWithText(TextField, 'Private key path'),
        findsOneWidget,
      );
      expect(find.widgetWithText(TextField, 'Key passphrase'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'SSH password'), findsNothing);
      await chooseAuth(tester, SftpAuthMethod.managedKey);
      await scrollToPublicKey(tester);
      await tester.tap(find.text('Copy public key'));
      await tester.pumpAndSettle();
      expect(copied, publicLine);
      expect(
        core.calls.where((call) => call.$1 == 'sftp_key_ensure').length,
        1,
      );
      expect(find.widgetWithText(TextField, 'Private key path'), findsNothing);
      await tester.tap(find.text('Save settings'));
      await tester.pumpAndSettle();
      expect(c.sftp['auth_method'], 'managed_key');
      expect(jsonDecode(c.preferences!.getString('sftp')!), {
        ...endpoint,
        'auth_method': 'managed_key',
        'backup_count': 10,
      });
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('saved managed selection auto-loads and failed setup can retry', (
    tester,
  ) async {
    var attempts = 0;
    final core = SftpTestCore()
      ..keyResponse = () async {
        if (++attempts == 1) {
          throw const CoreException('Device key could not be prepared.');
        }
        return publicKey;
      };
    await openSftpSettings(
      tester,
      core: core,
      config: {...endpoint, 'auth_method': 'managed_key'},
    );
    await tester.ensureVisible(find.text('Retry key setup'));
    await tester.pumpAndSettle();
    expect(find.text('Device key could not be prepared.'), findsOneWidget);
    await tester.tap(find.text('Retry key setup'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('Copy public key'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'pending managed key setup does not block close or use stale result',
    (tester) async {
      final pending = Completer<dynamic>();
      final core = SftpTestCore()..keyResponse = () => pending.future;
      await openSftpSettings(tester, core: core);
      await chooseAuth(tester, SftpAuthMethod.managedKey, pending: true);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      pending.complete(publicKey);
      await tester.pump();
      expect(find.text('Copy public key'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final size in [const Size(320, 667), const Size(390, 844)]) {
    testWidgets('managed SFTP controls fit phone $size', (tester) async {
      await openSftpSettings(
        tester,
        config: {...endpoint, 'auth_method': 'managed_key'},
        size: size,
      );
      await scrollToPublicKey(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Copy public key'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });
  }
}
