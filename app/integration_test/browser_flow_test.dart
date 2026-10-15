import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/vault_controller.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Installed extension fills real Rust login after actual app approval',
    (tester) async {
      final python = Platform.environment['RW_PASS_E2E_PYTHON'];
      final driverPath = Platform.environment['RW_PASS_E2E_DRIVER'];
      expect(
        python,
        isNotNull,
        reason: 'Run integration/browser_installed.py to isolate HOME/display.',
      );
      final driver = await Process.start(python!, [driverPath!, '--driver']);
      unawaited(driver.stdin.done.catchError((Object _) {}));
      final errors = <String>[];
      driver.stderr.transform(utf8.decoder).listen((line) {
        errors.add(line);
        debugPrint(line);
      });
      final events = StreamIterator(
        driver.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      Future<Map<String, dynamic>> next(String kind) async {
        expect(
          await events.moveNext().timeout(const Duration(seconds: 80)),
          isTrue,
          reason: errors.join(),
        );
        final event = jsonDecode(events.current) as Map<String, dynamic>;
        expect(event['event'], kind, reason: event.toString());
        return event;
      }

      void command(String value) =>
          driver.stdin.writeln(jsonEncode({'command': value}));
      addTearDown(() async {
        driver.kill();
        await events.cancel();
        await driver.exitCode.timeout(const Duration(seconds: 10));
      });
      final ready = await next('ready');
      debugPrint(
        'Installed extension ${ready['extension_id']} on ${ready['chromium']}',
      );
      final origin = ready['origin'] as String;
      SharedPreferences.setMockInitialValues({});
      final core = NativeVaultCore();
      final controller = VaultController(core: core);
      await tester.pumpWidget(RWPassApp(controller: controller));
      await tester.pumpAndSettle();
      controller.backgroundLock = false;
      final directory = await Directory(
        '${Platform.environment['HOME']}/real-browser-vault',
      ).create();
      final path = '${directory.path}/browser.kdbx';
      expect(
        await controller.unlock(
          path,
          'disposable-browser-master-password',
          create: true,
          name: 'Browser E2E',
        ),
        isTrue,
        reason: controller.error,
      );
      expect(
        await controller.mutate('upsert_entry', {
          'entry': {
            'title': 'Browser integration login',
            'username': 'e2e-user@example.test',
            'password': 'disposable-E2E-secret-43!',
            'url': '$origin/login',
            'notes': 'Disposable test data',
          },
        }),
        isTrue,
        reason: controller.error,
      );
      controller.browserEnabled = true;
      await controller.saveSettings();
      for (
        var i = 0;
        i < 100 &&
            !await File(
              '${Platform.environment['HOME']}/.rw-pass/runtime/browser.sock',
            ).exists();
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        await File(
          '${Platform.environment['HOME']}/.rw-pass/runtime/browser.sock',
        ).exists(),
        isTrue,
      );
      Future<void> waitForDialog() async {
        for (
          var i = 0;
          i < 300 && find.text('Allow browser autofill?').evaluate().isEmpty;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('Allow browser autofill?'), findsOneWidget);
        expect(find.text(origin), findsOneWidget);
      }

      command('approve');
      expect((await next('requested'))['popup_closed'], isTrue);
      await waitForDialog();
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Browser integration login'),
        ),
      );
      await tester.pumpAndSettle();
      command('responded');
      final approved = await next('result');
      expect(approved['passed'], isTrue);
      debugPrint(
        'PASS installed browser → native host → Flutter approval → Rust vault → web form; no submit',
      );
      command('deny');
      expect((await next('requested'))['popup_closed'], isTrue);
      await waitForDialog();
      await tester.tap(find.text('Deny'));
      await tester.pumpAndSettle();
      command('responded');
      expect((await next('result'))['passed'], isTrue);
      debugPrint('PASS actual app denial leaves both form fields empty');
      await controller.lock();
      await tester.pumpAndSettle();
      for (
        var i = 0;
        i < 100 &&
            await File(
              '${Platform.environment['HOME']}/.rw-pass/runtime/browser.sock',
            ).exists();
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect((await core.call('status'))['unlocked'], isFalse);
      command('locked');
      await next('requested');
      expect((await next('result'))['passed'], isTrue);
      expect(find.text('Allow browser autofill?'), findsNothing);
      debugPrint(
        'PASS locked Rust vault closes bridge and extension leaves form fields empty',
      );
      final bytes = await File(path).readAsBytes();
      expect(
        String.fromCharCodes(bytes).contains('disposable-E2E-secret-43!'),
        isFalse,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await directory.delete(recursive: true);
    },
  );
}
