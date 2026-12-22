import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/browser_bridge.dart';
import 'package:rw_pass/browser_extension.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/official_browser_service.dart';
import 'package:rw_pass/vault_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final resources = Platform.environment['RW_PASS_CHROMIUM_DIR'];
  test(
    'Packaged Chromium worker, native host and disposable vault',
    () async {
      final temp = await Directory('/tmp').createTemp('rw-chrome-');
      final home = temp.path;
      final bridge = BrowserBridge(
        runtimeDirectory: Directory('$home/.rw-pass/runtime'),
      );
      final controller = VaultController(core: NativeVaultCore())
        ..browserEnabled = true
        ..browserExtension = BrowserExtension.keepassxc;
      final service = OfficialBrowserService(controller);
      Process? client;
      try {
        expect(
          await controller.unlock(
            '$home/test.kdbx',
            'fixture-only',
            create: true,
            name: 'Chromium test',
          ),
          true,
        );
        final approvals = <String>[];
        await bridge.start(
          extension: BrowserExtension.keepassxc,
          onFill: (_) async => fail('Unexpected legacy request'),
          onUnlockRequested: () async => fail('No unsolicited unlock'),
          onKeePassxc: (request, association) => service.handle(
            request,
            association: association,
            approve: (a) async {
              final kind = a.data['kind'] as String;
              approvals.add(kind);
              return {
                'approved': kind == 'associate' || kind == 'save',
                'name': 'Chromium test',
              };
            },
          ),
        );
        client = await Process.start(
          'node',
          [
            '../integration/chromium/worker.cjs',
            resources!,
            File(
              '../browser/host/target/release/keepassxc-wrapper',
            ).absolute.path,
          ],
          environment: {'HOME': home},
        );
        final error = client.stderr.transform(utf8.decoder).join();
        final events = <String>[];
        await for (final event
            in client.stdout
                .transform(utf8.decoder)
                .transform(const LineSplitter())) {
          events.add(event);
          if (event == 'lock') {
            await controller.lock();
            client.stdin.writeln('locked');
          }
        }
        expect(await client.exitCode, 0, reason: await error);
        expect(events, ['lock', 'passed']);
        expect(approvals, ['associate', 'save']);
      } finally {
        client?.kill();
        await bridge.stop();
        service.dispose();
        controller.dispose();
        await temp.delete(recursive: true);
      }
    },
    skip: Platform.isWindows || resources == null,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
