import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/otp_widgets.dart';
import 'package:rw_pass/vault_controller.dart';

void main() {
  testWidgets(
    'Real Rust OTP saves, reopens and drives the code display',
    (tester) async {
      late VaultController c;
      late Directory temp;
      late String id;
      const secret = 'JBSWY3DPEHPK3PXP'; // Public disposable example only.
      await tester.runAsync(() async {
        temp = await Directory.systemTemp.createTemp('rw-pass-otp-ui-');
        c = VaultController(core: NativeVaultCore());
        await c.accept(
          await c.core.call('create', {
            'path': '${temp.path}/test.kdbx',
            'password': 'disposable-otp-test',
            'name': 'OTP test',
          }),
        );
        expect(
          await c.mutate('upsert_entry', {
            'entry': {
              'title': 'OTP fixture',
              'username': 'test@example.invalid',
            },
          }),
          isTrue,
        );
        id = c.vault!.entries.single.id;
        expect(
          await c.setOtp(id, c.sessionRevision, {'secret': secret}),
          isTrue,
        );
        await c.core.call('lock');
        await c.accept(
          await c.core.call('open', {
            'path': '${temp.path}/test.kdbx',
            'password': 'disposable-otp-test',
          }),
        );
        expect(c.vault!.entries.single.otpValid, isTrue);
        expect(
          c.vault!.entries.single.data.toString().contains(secret),
          isFalse,
        );
      });
      addTearDown(() async {
        c.dispose();
        await temp.delete(recursive: true);
      });
      final pending = Completer<Map<String, dynamic>>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OtpCodeView(
              identity: id,
              fetchCode: () => pending.future,
              onCopy: (_) async {},
            ),
          ),
        ),
      );
      final code = (await tester.runAsync(
        () => c.otpCode(id, c.sessionRevision),
      ))!;
      pending.complete(code);
      await tester.pumpAndSettle();
      final value = code['code'] as String;
      expect(
        find.text('${value.substring(0, 3)} ${value.substring(3)}'),
        findsOneWidget,
      );
      expect(find.textContaining('Expires in'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        expect(await c.removeOtp(id, c.sessionRevision), isTrue);
        expect(c.vault!.entries.single.hasOtp, isFalse);
        await c.core.call('lock');
      });
    },
    skip: Platform.environment['RW_PASS_CORE_LIBRARY'] == null,
  );
}
