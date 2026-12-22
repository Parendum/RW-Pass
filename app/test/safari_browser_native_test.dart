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
  final app = Platform.environment['RW_PASS_SAFARI_APP'];
  test(
    'Packaged Safari client, Swift socket, helper and disposable vault',
    () async {
      final temp = await Directory('/private/tmp').createTemp('rw-safari-');
      final home = temp.path;
      final bridge = BrowserBridge(
        runtimeDirectory: Directory('$home/.rw-pass/runtime'),
      );
      final controller = VaultController(core: NativeVaultCore())
        ..browserEnabled = true
        ..browserExtension = BrowserExtension.keepassxc;
      final service = OfficialBrowserService(controller);
      Process? helper;
      Process? client;
      try {
        final signature = await Process.run('codesign', [
          '--verify',
          '--deep',
          '--strict',
          app!,
        ]);
        expect(signature.exitCode, 0, reason: signature.stderr);
        final compile = await Process.run('swiftc', [
          'macos/SafariWebExtension/SafariSocket.swift',
          '../integration/safari/main.swift',
          '-o',
          '$home/probe',
        ]);
        expect(compile.exitCode, 0, reason: compile.stderr);
        expect(
          await controller.unlock(
            '$home/test.kdbx',
            'fixture-only',
            create: true,
            name: 'Safari test',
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
                'name': 'Safari test',
              };
            },
          ),
        );
        helper = await Process.start(
          '$app/Contents/MacOS/rw-pass-browser-host',
          ['--safari', home],
          environment: {'HOME': home},
        );
        final socket = '$home/rw.sock';
        for (
          var i = 0;
          i < 100 &&
              await FileSystemEntity.type(socket) !=
                  FileSystemEntityType.unixDomainSock;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(
          await FileSystemEntity.type(socket),
          FileSystemEntityType.unixDomainSock,
        );
        client = await Process.start('node', [
          '../integration/safari/client.cjs',
          '$app/Contents/PlugIns/SafariWebExtension.appex/Contents/Resources',
          '$home/probe',
          socket,
        ]);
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
        await helper.stdin.close();
        expect(await helper.exitCode.timeout(const Duration(seconds: 3)), 0);
        expect(
          await FileSystemEntity.type(socket),
          FileSystemEntityType.notFound,
        );
      } finally {
        client?.kill();
        helper?.kill();
        await bridge.stop();
        service.dispose();
        controller.dispose();
        await temp.delete(recursive: true);
      }
    },
    skip: !Platform.isMacOS || app == null,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
