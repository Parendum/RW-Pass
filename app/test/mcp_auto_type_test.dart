import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/mcp_auto_type.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('rw_pass/desktop');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final driver = McpAutoType(channel: channel);
  final plan = {
    'origin': 'https://example.org',
    'steps': [
      {'kind': 'USERNAME', 'value': 'é🔐'},
      {'kind': 'TAB'},
      {'kind': 'PASSWORD', 'value': '{TAB}!'},
    ],
  };
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'presets and custom patterns cannot submit, inject keys or append a tab',
    () {
      for (final key in autoTypePatterns.keys.where((k) => k.startsWith('{'))) {
        expect(validAutoTypeSequence(key), isTrue);
      }
      for (final key in [
        '',
        '{ENTER}',
        'abc',
        '{PASSWORD}{TAB}',
        '{USERNAME}{TAB}{USERNAME}',
        '{USERNAME}{TAB}{TAB}{TAB}{TAB}{TOTP}',
      ]) {
        expect(validAutoTypeSequence(key), isFalse);
      }
    },
  );

  test(
    'Auto-Type emits only scalar text and explicit Tab, then releases the target',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      expect(await driver.send(plan, () => true), isTrue);
      expect(calls.first.method, 'autoTypeBegin');
      expect(calls.first.arguments, {'origin': 'https://example.org'});
      expect(calls.last.method, 'autoTypeEnd');
      final sends = calls
          .where((c) => c.method == 'autoTypeSend')
          .map((c) => c.arguments as Map)
          .toList();
      expect(sends.map((s) => s['value'] ?? '→').join(), 'é🔐→{TAB}!');
      expect(sends.where((s) => s['kind'] == 'TAB'), hasLength(1));
    },
  );

  for (final failure in ['origin', 'revocation', 'focus', 'expiry']) {
    test('stops on $failure and never sends a later secret', () async {
      var active = true;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'autoTypeBegin') return failure != 'origin';
        if (call.method == 'autoTypeSend') {
          if (failure == 'revocation') active = false;
          if (failure == 'focus') return false;
        }
        return true;
      });
      final expire = {
        'origin': 'https://example.org',
        'steps': [
          {'kind': 'TOTP', 'value': '123456', 'expires': 1},
        ],
      };
      expect(
        await driver.send(failure == 'expiry' ? expire : plan, () => active),
        isFalse,
      );
      expect(calls.last, 'autoTypeEnd');
      expect(
        calls.where((c) => c == 'autoTypeSend'),
        hasLength({'expiry', 'origin'}.contains(failure) ? 0 : 1),
      );
    });
  }
}
