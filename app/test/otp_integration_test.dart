import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/otp_widgets.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'widget_test.dart' show FakeCore;

class OtpCore extends FakeCore {
  Completer<dynamic>? pendingCode;
  bool failSave = false;
  int reads = 0;
  Map<String, dynamic> config = {
    'secret': 'JBSWY3DPEHPK3PXP',
    'algorithm': 'SHA1',
    'digits': 6,
    'period': 30,
    'steam': false,
  };
  void configured(bool enabled) {
    data = {
      ...data,
      'entries': [
        for (final entry in data['entries'])
          {
            ...entry,
            'otp': {'configured': enabled, 'valid': enabled},
          },
      ],
    };
  }

  Map<String, dynamic> code() => {
    'code': (++reads).toString().padLeft(6, '0'),
    'period': 30,
    'remaining': 25,
    'valid_until': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 25,
    'digits': 6,
    'steam': false,
  };

  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    final result = await super.call(op, args);
    if (op == 'otp_code') return pendingCode?.future ?? code();
    if (op == 'otp_get') return Map<String, dynamic>.from(config);
    if (op == 'otp_preview') {
      return {
        ...code(),
        'config': {...config, ...args['config']},
      };
    }
    if (op == 'otp_set') {
      config = Map<String, dynamic>.from(args['config']);
      configured(true);
      return data;
    }
    if (op == 'otp_remove') {
      configured(false);
      return data;
    }
    if (op == 'save' && failSave) {
      throw const CoreException('Save conflict', 'conflict');
    }
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  String? clipboard;
  setUp(() {
    clipboard = null;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, (call) async {
          if (call.method == 'hasUnlockSecret') return false;
          if (call.method.endsWith('Status')) return {'available': false};
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = call.arguments['text'];
          }
          if (call.method == 'Clipboard.getData') return {'text': clipboard};
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test(
    'OTP mutations save once and a save conflict retains repairable state',
    () async {
      final core = OtpCore();
      final c = VaultController(core: core);
      addTearDown(c.dispose);
      await c.accept(core.data);
      final session = c.sessionRevision;
      expect(await c.setOtp('one', session, core.config), isTrue);
      expect(core.requests, ['otp_set', 'save']);
      expect(c.vault!.entries.single.otpValid, isTrue);
      core.failSave = true;
      expect(await c.removeOtp('one', session), isFalse);
      expect(c.vault!.entries.single.hasOtp, isFalse);
      expect(c.error, 'Save conflict');
      expect(c.busy, isFalse);
    },
  );

  test(
    'Code reads never save; copy fetches a fresh code and clears on lock',
    () async {
      final core = OtpCore()..configured(true);
      final c = VaultController(core: core);
      addTearDown(c.dispose);
      await c.accept(core.data);
      final session = c.sessionRevision;
      final first = await c.otpCode('one', session);
      await c.copyOtp('one', session);
      expect(clipboard, isNot(first['code']));
      expect(core.requests, ['otp_code', 'otp_code']);
      await c.lock();
      expect(clipboard, '');
      expect(await c.setOtp('one', session, core.config), isFalse);
    },
  );

  test(
    'Delayed code and secret responses cannot escape a locked session',
    () async {
      final core = OtpCore()..configured(true);
      final c = VaultController(core: core);
      addTearDown(c.dispose);
      await c.accept(core.data);
      core.pendingCode = Completer<dynamic>();
      final read = c.copyOtp('one', c.sessionRevision);
      final rejected = expectLater(read, throwsA(isA<CoreException>()));
      await c.lock();
      core.pendingCode!.complete(core.code());
      await rejected;
      expect(clipboard, isNull);
    },
  );

  testWidgets('Polling does not extend automatic locking', (tester) async {
    final core = OtpCore()..configured(true);
    final c = VaultController(core: core)..lockMinutes = 1;
    await c.accept(core.data);
    c.touch();
    final session = c.sessionRevision;
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(seconds: 10));
      await c.otpCode('one', session);
    }
    await tester.pump(const Duration(seconds: 11));
    expect(c.vault, isNull);
    c.dispose();
  });

  testWidgets(
    'Desktop copy opens setup; saving and removing persist OTP',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final core = OtpCore();
      final c = VaultController(core: core);
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      await c.accept(core.data);
      c.select('one');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Copy TOTP (Ctrl+T)'));
      await tester.pumpAndSettle();
      expect(find.byType(OtpSetupDialog), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Secret key or otpauth URI'),
        'JBSWY3DPEHPK3PXP',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(c.selected!.hasOtp, isTrue);
      expect(core.requests.where((op) => op == 'otp_set'), hasLength(1));
      expect(find.byType(OtpCodeView), findsOneWidget);
      await tester.tap(find.text('Entry'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove TOTP…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.selected!.hasOtp, isTrue);
      await tester.tap(find.text('Entry'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove TOTP…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(c.selected!.hasOtp, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'Desktop TOTP shortcuts copy fresh codes and show a lock-bound dialog',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final core = OtpCore()..configured(true);
      final c = VaultController(core: core);
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      await c.accept(core.data);
      c.select('one');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('entry-one')));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(clipboard, matches(RegExp(r'^\d{6}$')));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('Time-based one-time password'), findsOneWidget);
      await c.lock();
      await tester.pumpAndSettle();
      expect(find.text('Time-based one-time password'), findsNothing);
      expect(clipboard, '');
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'Mobile code is in entry details and lock dismisses setup',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final core = OtpCore()..configured(true);
      final c = VaultController(core: core);
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      await c.accept(core.data);
      c.select('one');
      await tester.pumpAndSettle();
      final codeView = find.byType(OtpCodeView);
      expect(tester.widget<OtpCodeView>(codeView).mobile, isTrue);
      await tester.ensureVisible(find.text('Edit one-time code'));
      await tester.tap(find.text('Edit one-time code'));
      await tester.pumpAndSettle();
      expect(find.byType(OtpSetupDialog), findsOneWidget);
      await c.lock();
      await tester.pumpAndSettle();
      expect(find.byType(OtpSetupDialog), findsNothing);
      expect(find.byType(OtpCodeView), findsNothing);
      expect(core.requests.where((op) => op == 'otp_set'), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}
