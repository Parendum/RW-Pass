import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:rw_pass/mcp_auto_type.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/mcp_service.dart';
import 'package:rw_pass/vault_controller.dart';

class _Client {
  _Client(this.process)
    : lines = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
  final Process process;
  final StreamIterator<String> lines;
  int serial = 0;
  static Future<_Client> start(String executable, String home) async {
    final p = await Process.start(
      executable,
      [],
      environment: {Platform.isWindows ? 'LOCALAPPDATA' : 'HOME': home},
    );
    final client = _Client(p);
    addTearDown(() async {
      await p.stdin.close();
      await client.lines.cancel();
      await p.exitCode.timeout(
        const Duration(seconds: 3),
        onTimeout: () {
          p.kill();
          return -1;
        },
      );
    });
    final result = await client.rpc('initialize', {
      'protocolVersion': '2025-11-25',
      'clientInfo': {'name': 'Fixture', 'version': '1.0'},
      'capabilities': {},
    });
    expect(result['protocolVersion'], '2025-11-25');
    p.stdin.writeln(
      jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
    );
    expect(
      (await client.rpc('tools/list', {}))['tools'],
      hasLength(Platform.isMacOS ? 6 : 5),
    );
    return client;
  }

  Future<dynamic> rpc(String method, Map<String, dynamic> params) async {
    process.stdin.writeln(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': ++serial,
        'method': method,
        'params': params,
      }),
    );
    expect(await lines.moveNext().timeout(const Duration(seconds: 15)), isTrue);
    final r = jsonDecode(lines.current);
    expect(r['id'], serial);
    return r['result'];
  }

  Future<dynamic> call(
    String name, [
    Map<String, dynamic> args = const {},
    bool error = false,
  ]) async {
    final result = await rpc('tools/call', {'name': name, 'arguments': args});
    expect(
      result['isError'] == true,
      error,
      reason: result['isError'] == true ? result['content'][0]['text'] : null,
    );
    if (!error) return jsonDecode(result['content'][0]['text']);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final executable = Platform.environment['RW_PASS_MCP'];
  test(
    'real MCP helper and encrypted KDBX deliver only a status for Auto-Type',
    () async {
      final dir = await Directory('/private/tmp').createTemp('rw-type-');
      final c = VaultController(core: NativeVaultCore());
      final calls = <MethodCall>[];
      var grants = 0;
      const channel = MethodChannel('test/typing');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      final service = McpService(
        c,
        (name, cancelled) async {
          grants++;
          return true;
        },
        autoType: McpAutoType(channel: channel),
        runtimeDirectory: Directory('${dir.path}/.rw-pass/runtime'),
      );
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        await service.setEnabled(false);
        service.dispose();
        await c.lock();
        c.dispose();
        await dir.delete(recursive: true);
      });
      final agent = await _Client.start(executable!, dir.path);
      await service.setEnabled(true);
      expect(
        await c.unlock('${dir.path}/dummy.kdbx', 'fixture', create: true),
        isTrue,
      );
      expect(
        await service.saveEntry({
          'title': 'Fixture',
          'username': 'demo',
          'password': 'secret',
          'url': 'https://example.org/login',
        }, 'type'),
        isTrue,
      );
      final args = {'id': c.vault!.entries.single.id};
      await agent.call('auto_type', args, true);
      expect(grants, 0);
      await service.setAutoType(true);
      // Approval steals focus, so the first request must not type.
      await agent.call('auto_type', args, true);
      expect(calls, isEmpty);
      await agent.call('get_entry', args, true);
      await agent.call('get_totp', args, true);
      expect(await agent.call('auto_type', args), {'sent': true});
      expect(
        calls
            .where((c) => c.method == 'autoTypeSend')
            .map((c) => c.arguments['value'] ?? '→')
            .join(),
        'demo→secret',
      );
      calls.clear();
      await agent.call('auto_type', {...args, 'pattern': '{ENTER}'}, true);
      await agent.call('auto_type', {...args, 'text': 'test'}, true);
      expect(await service.setAccess('entry', args['id']!, 'deny'), isTrue);
      await agent.call('auto_type', args, true);
      expect(calls.where((c) => c.method == 'autoTypeSend'), isEmpty);
      expect(grants, 1);
      await service.setAutoType(false);
      expect(service.sessions, isEmpty);
    },
    skip: executable == null || !Platform.isMacOS
        ? 'Requires the macOS helper'
        : false,
  );
  test(
    'stdio processes, permission changes and unlock lifetimes with a real KDBX',
    () async {
      final dir =
          await (Platform.isWindows ? Directory.systemTemp : Directory('/tmp'))
              .createTemp('rw-mcp-');
      final path = '${dir.path}/synthetic.kdbx';
      final c = VaultController(core: NativeVaultCore());
      final approvalLog = <String>[];
      bool allow = true;
      Completer<bool>? delayed;
      final service = McpService(
        c,
        (name, cancelled) async {
          approvalLog.add(name);
          return delayed == null ? allow : await delayed.future;
        },
        runtimeDirectory: Directory(
          '${dir.path}/${Platform.isWindows ? 'RWPass' : '.rw-pass'}/runtime',
        ),
      );
      addTearDown(() async {
        await service.setEnabled(false);
        service.dispose();
        await c.lock();
        c.dispose();
        await dir.delete(recursive: true);
      });
      final first = await _Client.start(executable!, dir.path);
      await first.call('search_entries', {}, true);
      expect(service.enabled, isFalse);
      await service.setEnabled(true);
      expect(service.enabled, isTrue, reason: service.error);
      await first.call('search_entries', {}, true);
      expect(approvalLog, isEmpty);
      expect(
        await c.unlock(path, 'fixture', create: true),
        isTrue,
        reason: c.error,
      );
      expect(
        await c.mutate('upsert_entry', {
          'entry': {'title': 'Unshared', 'password': 'protected'},
        }),
        isTrue,
      );
      final id = c.vault!.entries.single.id;
      expect((await first.call('search_entries'))['items'], isEmpty);
      await first.call('get_entry', {'id': id}, true);
      final root = c.vault!.groups.first.id;
      expect(await service.setAccess('group', root, 'deny'), isTrue);
      expect(
        await service.saveEntry({
          'id': id,
          'title': 'Shared exception',
        }, 'allow'),
        isTrue,
      );
      expect(c.vault!.entries.single.mcp.allowed, isTrue);
      expect(
        (await first.call('get_entry', {'id': id}))['password'],
        'protected',
      );
      expect(await service.saveEntry({'id': id}, 'inherit'), isTrue);
      await first.call('get_entry', {'id': id}, true);
      expect(await service.setAccess('group', root, 'allow'), isTrue);
      expect(
        (await first.call('get_entry', {'id': id}))['title'],
        'Shared exception',
      );
      expect(await service.saveEntry({'id': id}, 'deny'), isTrue);
      await first.call('get_entry', {'id': id}, true);
      final newEntry = await first.call('create_entry', {
        'title': 'Synthetic',
        'password': 'test',
        'notes': 'Fixture notes',
      });
      expect(
        (await first.call('get_entry', {'id': newEntry['id']}))['notes'],
        'Fixture notes',
      );
      expect(approvalLog.single, startsWith('Fixture · #'));
      final second = await _Client.start(executable, dir.path);
      allow = false;
      await second.call('search_entries', {}, true);
      expect(approvalLog, hasLength(2));
      expect(service.sessions, hasLength(1));
      allow = true;
      await second.call('search_entries');
      expect(service.sessions, hasLength(2));
      expect(service.sessions.map((s) => s.label).toSet(), hasLength(2));
      service.revoke(service.sessions.first);
      expect(service.sessions, hasLength(1));
      await first.call('search_entries');
      expect(approvalLog, hasLength(4));
      await c.lock();
      expect(service.sessions, isEmpty);
      await second.call('get_entry', {'id': newEntry['id']}, true);
      expect(await c.unlock(path, 'fixture'), isTrue);
      expect((await second.call('search_entries'))['items'], hasLength(1));
      expect(approvalLog, hasLength(5));
      delayed = Completer<bool>();
      final waiting = first.call('search_entries', {}, true);
      while (approvalLog.length < 6) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await c.lock();
      delayed.complete(true);
      await waiting;
      expect(service.sessions, isEmpty);
      await service.setEnabled(false);
      await second.call('search_entries', {}, true);
    },
    skip: executable == null ? 'Set RW_PASS_MCP to the compiled helper' : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
