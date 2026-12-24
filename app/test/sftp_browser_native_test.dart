import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/browser_extension.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/official_browser_service.dart';
import 'package:rw_pass/vault_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Paired browser fills and vault locks while SSH waits for a greeting',
    () async {
      final dir = await Directory.systemTemp.createTemp('rw-pass-fill-');
      final path = '${dir.path}/test.kdbx';
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final core = NativeVaultCore();
      final c = VaultController(core: core)
        ..browserEnabled = true
        ..browserExtension = BrowserExtension.keepassxc;
      final service = OfficialBrowserService(c);
      Socket? peer;
      try {
        await File(
          '../core/tests/fixtures/test_db_with_password.kdbx',
        ).copy(path);
        expect(await c.unlock(path, 'demopass'), isTrue);
        expect(
          await c.mutate('upsert_entry', {
            'entry': {
              'title': 'Loopback login',
              'username': 'tester',
              'password': 'disposable',
              'url': 'https://fill.example.org',
            },
          }),
          isTrue,
        );
        const key = 'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=';
        final pairing = await service.handle({
          'action': 'associate',
          'key': key,
          'idKey': key,
        }, approve: (_) async => {'approved': true, 'name': 'test browser'});
        expect(pairing['success'], 'true');
        c.configureSftp({
          'host': server.address.address,
          'port': server.port,
          'username': 'tester',
          'password': 'unused',
          'remote_path': '/test.kdbx',
          'host_key_sha256': 'SHA256:unused-test-fingerprint',
        }, cachePath: c.vault!.path); // Rust resolves macOS temporary symlinks.
        final accepted = server.first;
        final sync = c.synchronize();
        peer = await accepted.timeout(const Duration(seconds: 5));
        // No server greeting until after the fill. A shared worker or a held
        // vault mutex would queue every request behind the SSH timeout.
        const limit = Duration(seconds: 3);
        const identity = {'id': 'test browser', 'key': key};
        Future<Map<String, dynamic>> read(Map<String, dynamic> request) =>
            service
                .handle(
                  request,
                  association: identity,
                  approve: (_) async => fail('Unexpected browser approval'),
                )
                .timeout(limit);
        expect((await read({'action': 'get-databasehash'}))['success'], 'true');
        expect(
          (await read({'action': 'test-associate', ...identity}))['success'],
          'true',
        );
        final result = await read({
          'action': 'get-logins',
          'url': 'https://fill.example.org',
        });
        expect(result['entries'][0]['password'], 'disposable');
        await expectLater(
          read({'action': 'set-login'}),
          throwsA(
            isA<BrowserRequestError>().having(
              (e) => e.code,
              'code',
              'browser_busy',
            ),
          ),
        );
        expect(c.busy, isTrue);
        await c.lock().timeout(limit);
        expect((await core.call('status'))['unlocked'], isFalse);
        peer.destroy();
        expect(await sync, isFalse);
        expect(c.vault, isNull);
      } finally {
        peer?.destroy();
        await server.close();
        service.dispose();
        c.dispose();
        await dir.delete(recursive: true);
      }
    },
    skip: Platform.environment['RW_PASS_CORE_LIBRARY'] == null,
  );
}
