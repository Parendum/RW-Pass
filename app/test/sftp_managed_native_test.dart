import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'real Rust managed SSH key uses current support path and returns public data only',
    () async {
      SharedPreferences.setMockInitialValues({});
      final temp = await Directory.systemTemp.createTemp(
        'rw-pass-managed-native-',
      );
      final support = Directory('${temp.path}/application-support');
      final c = VaultController(
        core: NativeVaultCore(),
        applicationSupportDirectory: () async => support,
      );
      c.preferences = await SharedPreferences.getInstance();
      try {
        final first = await c.ensureManagedSftpKey();
        final again = await c.ensureManagedSftpKey();
        expect(again, first);
        expect(first.keys, unorderedEquals(['public_key', 'fingerprint']));
        expect(first['public_key'], startsWith('ssh-ed25519 '));
        expect(first['fingerprint'], startsWith('SHA256:'));
        expect(
          await File('${support.path}/ssh/identity_ed25519').exists(),
          isTrue,
        );
        c.configureSftp({
          'host': 'example.invalid',
          'port': 22,
          'username': 'qa',
          'remote_path': '/qa.kdbx',
          'auth_method': 'managed_key',
          'managed_key_directory': '/stale-sandbox',
        });
        expect(
          (await c.resolveSftpConfig())['managed_key_directory'],
          '${support.path}/ssh',
        );
        await c.saveSettings();
        final stored = c.preferences!.getString('sftp')!;
        expect(stored, isNot(contains(temp.path)));
        expect(stored, isNot(contains(first['public_key'] as String)));
        expect(jsonDecode(stored), {
          'host': 'example.invalid',
          'port': 22,
          'username': 'qa',
          'remote_path': '/qa.kdbx',
          'auth_method': 'managed_key',
        });
        expect(c.vault, isNull); // Key setup requires no unlocked vault.
      } finally {
        c.dispose();
        await temp.delete(recursive: true);
      }
    },
    skip: Platform.environment['RW_PASS_CORE_LIBRARY'] == null,
  );
}
