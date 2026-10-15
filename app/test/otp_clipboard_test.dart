import 'dart:async';

import 'package:flutter/services.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/vault_controller.dart';

const _entry = 'otp-entry';
final _controllers = <VaultController>[];

void clipboardTest(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        for (final controller in _controllers) {
          controller.dispose();
        }
        _controllers.clear();
        await tester.pump();
      }
    });
final _snapshot = <String, dynamic>{
  'path': '/tmp/otp-disposable.kdbx',
  'name': 'OTP disposable',
  'groups': [
    {'id': 'root', 'name': 'Root'},
  ],
  'entries': [
    {
      'id': _entry,
      'title': 'Disposable OTP',
      'group_id': 'root',
      'otp': {'configured': true, 'valid': true},
    },
  ],
};

class _Core implements VaultCore {
  Completer<Map<String, dynamic>>? delayedCode;
  int reads = 0;
  bool unlocked = true;
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (op == 'otp_code') {
      reads++;
      return delayedCode == null ? {'code': '123456'} : delayedCode!.future;
    }
    if (op == 'status') return {'unlocked': unlocked, 'dirty': false};
    if (op == 'lock') {
      unlocked = false;
      return null;
    }
    return _snapshot;
  }

  @override
  void dispose() {}
}

class _Clipboard {
  String? value;
  final writes = <String>[];
  Completer<void>? holdFirstWrite;
  int _writeCalls = 0;
  Future<dynamic> handle(MethodCall call) async {
    if (call.method == 'Clipboard.setData') {
      final text = call.arguments['text'] as String;
      if (_writeCalls++ == 0 && holdFirstWrite != null) {
        await holdFirstWrite!.future;
      }
      value = text;
      writes.add(text);
      return null;
    }
    if (call.method == 'Clipboard.getData') return {'text': value};
    return null;
  }
}

Future<(_Core, VaultController, _Clipboard)> setup(WidgetTester tester) async {
  final core = _Core(), clipboard = _Clipboard();
  final controller = VaultController(core: core);
  _controllers.add(controller);
  await controller.accept(_snapshot);
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, clipboard.handle);
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        PlatformService.channel,
        (call) async => call.method == 'hasUnlockSecret' ? false : null,
      );
  addTearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });
  return (core, controller, clipboard);
}

void main() {
  clipboardTest('Lock while OTP read is pending never writes a code', (
    tester,
  ) async {
    final (core, c, clipboard) = await setup(tester);
    core.delayedCode = Completer<Map<String, dynamic>>();
    final copying = c.copyOtp(_entry, c.sessionRevision);
    final rejected = expectLater(copying, throwsA(isA<CoreException>()));
    await tester.pump();
    final locking = c.lock();
    core.delayedCode!.complete({'code': '654321'});
    await rejected;
    await locking;
    expect(clipboard.writes, isEmpty);
  });

  clipboardTest('Late OTP write is removed before a newer unrelated copy', (
    tester,
  ) async {
    final (_, c, clipboard) = await setup(tester);
    clipboard.holdFirstWrite = Completer<void>();
    final copying = c.copyOtp(_entry, c.sessionRevision);
    final rejected = expectLater(copying, throwsA(isA<CoreException>()));
    await tester.pump();
    final locking = c.lock();
    final newer = c.copy('newer-user-copy');
    clipboard.holdFirstWrite!.complete();
    await rejected;
    await locking;
    await newer;
    expect(clipboard.writes, ['123456', '', 'newer-user-copy']);
    expect(clipboard.value, 'newer-user-copy');
  });

  clipboardTest('Lock with a late OTP write and no newer copy clears it', (
    tester,
  ) async {
    final (_, c, clipboard) = await setup(tester);
    clipboard.holdFirstWrite = Completer<void>();
    final copying = c.copyOtp(_entry, c.sessionRevision);
    final rejected = expectLater(copying, throwsA(isA<CoreException>()));
    await tester.pump();
    final locking = c.lock();
    clipboard.holdFirstWrite!.complete();
    await rejected;
    await locking;
    expect(clipboard.value, '');
    expect(clipboard.writes, ['123456', '']);
  });

  clipboardTest(
    'Queued OTP fetch happens only after preceding clipboard operation',
    (tester) async {
      final (core, c, clipboard) = await setup(tester);
      clipboard.holdFirstWrite = Completer<void>();
      final previous = c.copy('previous');
      await tester.pump();
      final otp = c.copyOtp(_entry, c.sessionRevision);
      await tester.pump();
      expect(
        core.reads,
        0,
      ); // Do not fetch a code that can expire in the queue.
      clipboard.holdFirstWrite!.complete();
      await previous;
      await otp;
      expect(core.reads, 1);
      expect(clipboard.value, '123456');
    },
  );

  clipboardTest(
    'Value-scoped clear preserves external clipboard and later local copy',
    (tester) async {
      final (_, c, clipboard) = await setup(tester);
      await c.copy('old-copy');
      clipboard.value = 'external-copy';
      await c.clearClipboard();
      expect(clipboard.value, 'external-copy');
      await c.copy('old-copy');
      final clearing = c.clearClipboard();
      final later = c.copy('new-copy');
      await clearing;
      await later;
      expect(clipboard.value, 'new-copy');
      await tester.pump(const Duration(seconds: 30));
      expect(clipboard.value, '');
    },
  );

  clipboardTest('Clipboard errors do not poison later queued copies', (
    tester,
  ) async {
    final (_, c, clipboard) = await setup(tester);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          SystemChannels.platform,
          (_) async => throw PlatformException(code: 'clipboard-unavailable'),
        );
    await expectLater(c.copy('failed'), throwsA(isA<PlatformException>()));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, clipboard.handle);
    await c.copy('recovered');
    expect(clipboard.value, 'recovered');
  });
  clipboardTest('Expired OTP response is rejected before any clipboard write', (
    tester,
  ) async {
    final (core, c, clipboard) = await setup(tester);
    core.delayedCode = Completer<Map<String, dynamic>>();
    final copying = c.copyOtp(_entry, c.sessionRevision);
    final rejected = expectLater(
      copying,
      throwsA(
        isA<CoreException>().having(
          (e) => e.message,
          'expiry',
          contains('expired'),
        ),
      ),
    );
    await tester.pump();
    core.delayedCode!.complete({'code': 'expired-code', 'valid_until': 1});
    await rejected;
    expect(clipboard.writes, isEmpty);
  });
  clipboardTest(
    'Failed OTP lookup preserves the previous password expiry timer',
    (tester) async {
      final (core, c, clipboard) = await setup(tester);
      await c.copy('previous-owned-password');
      await tester.pump(const Duration(seconds: 20));
      core.delayedCode = Completer<Map<String, dynamic>>();
      final copying = c.copyOtp(_entry, c.sessionRevision);
      final failed = expectLater(copying, throwsA(isA<CoreException>()));
      await tester.pump();
      core.delayedCode!.completeError(const CoreException('Code unavailable'));
      await failed;
      expect(clipboard.value, 'previous-owned-password');
      await tester.pump(const Duration(seconds: 10));
      expect(clipboard.value, '');
    },
  );

  clipboardTest(
    'Failed replacement write preserves the previous password expiry timer',
    (tester) async {
      final (_, c, clipboard) = await setup(tester);
      await c.copy('previous-owned-password');
      await tester.pump(const Duration(seconds: 20));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              throw PlatformException(code: 'clipboard-unavailable');
            }
            return clipboard.handle(call);
          });
      await expectLater(
        c.copy('failed-replacement'),
        throwsA(isA<PlatformException>()),
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, clipboard.handle);
      await tester.pump(const Duration(seconds: 10));
      expect(clipboard.value, '');
    },
  );
}
