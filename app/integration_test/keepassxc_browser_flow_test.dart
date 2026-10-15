import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/browser_extension.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/vault_controller.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Signed official Firefox dropdown selects two logins, saves and supplies TOTP',
    (tester) async {
      final python = Platform.environment['RW_PASS_E2E_PYTHON'];
      final driverPath = Platform.environment['RW_PASS_E2E_DRIVER'];
      expect(
        python,
        isNotNull,
        reason: 'Run integration/keepassxc_firefox_installed.py for isolation.',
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
          await events.moveNext().timeout(const Duration(seconds: 90)),
          isTrue,
          reason: errors.join(),
        );
        final event = jsonDecode(events.current) as Map<String, dynamic>;
        expect(event['event'], kind, reason: event.toString());
        return event;
      }

      String? entryId;
      List<String> matchingUuids = const [];
      void command(String value) => driver.stdin.writeln(
        jsonEncode({
          'command': value,
          if (entryId != null) 'entry_uuid': entryId.replaceAll('-', ''),
          if (matchingUuids.isNotEmpty) 'matching_uuids': matchingUuids,
        }),
      );
      addTearDown(() async {
        driver.kill();
        await events.cancel();
        await driver.exitCode.timeout(const Duration(seconds: 10));
      });
      final ready = await next('ready');
      debugPrint(
        'Testing signed KeePassXC-Browser ${ready['extension_version']} on ${ready['firefox']}',
      );
      final origin = ready['origin'] as String;
      SharedPreferences.setMockInitialValues({});
      final core = NativeVaultCore();
      final controller = VaultController(core: core);
      await tester.pumpWidget(RWPassApp(controller: controller));
      await tester.pumpAndSettle();
      controller.backgroundLock = false;
      final path = '${Platform.environment['HOME']}/official-browser.kdbx';
      const password = 'disposable-browser-master-password';
      expect(
        await controller.unlock(
          path,
          password,
          create: true,
          name: 'Official browser E2E',
        ),
        isTrue,
        reason: controller.error,
      );
      expect(
        await controller.mutate('upsert_entry', {
          'entry': {
            'title': 'A Browser integration login',
            'username': 'e2e-user@example.test',
            'password': 'disposable-E2E-secret-43!',
            'url': '$origin/login',
            'notes': 'Retain this note',
          },
        }),
        isTrue,
        reason: controller.error,
      );
      entryId = controller.vault!.entries.single.id;
      expect(
        await controller.mutate('otp_set', {
          'id': entryId,
          'config': {'secret': 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'},
        }),
        isTrue,
      );
      expect(
        await controller.mutate('upsert_entry', {
          'entry': {
            'title': 'Z Browser integration login',
            'username': 'second-user@example.test',
            'password': 'disposable-second-E2E-secret-72!',
            'url': '$origin/second-login',
          },
        }),
        isTrue,
        reason: controller.error,
      );
      expect(controller.vault!.entries, hasLength(2));
      matchingUuids = controller.vault!.entries
          .map((entry) => entry.id.replaceAll('-', ''))
          .toList();
      controller.browserEnabled = true;
      controller.browserExtension = BrowserExtension.both;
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
      Future<Map<String, dynamic>> nextResultWithoutFillApproval() async {
        final response = events.moveNext().timeout(const Duration(seconds: 90));
        var finished = false;
        unawaited(
          response.then(
            (_) {
              finished = true;
            },
            onError: (Object _) {
              finished = true;
            },
          ),
        );
        // Paired official lookups must populate the browser's own chooser.
        // Pump native events, but reject any obsolete in-app fill approval.
        for (var i = 0; i < 400 && !finished; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          expect(
            find.byKey(const ValueKey('official-browser-approval-fill')),
            findsNothing,
            reason: 'Official login selection belongs to the browser dropdown',
          );
        }
        expect(await response, isTrue, reason: errors.join());
        final result = jsonDecode(events.current) as Map<String, dynamic>;
        expect(result['event'], 'result');
        return result;
      }

      Future<void> approve(String mode, {bool deny = false}) async {
        command(mode);
        await next('requested');
        final button = find.byKey(const ValueKey('official-browser-approve'));
        for (var i = 0; i < 400 && button.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(button, findsOneWidget, reason: 'Missing $mode approval');
        await tester.pumpAndSettle();
        await tester.tap(
          deny ? find.byKey(const ValueKey('official-browser-deny')) : button,
        );
        await tester.pumpAndSettle();
        command('responded');
        final result = await nextResultWithoutFillApproval();
        expect(result['passed'], isTrue);
        debugPrint(
          'PASS actual signed Firefox $mode ${deny ? 'denied' : 'approved'}',
        );
      }

      Future<void> unlockFromBrowserDialog() async {
        final dialog = find.text('Unlock your vault');
        for (var i = 0; i < 150 && dialog.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(
          dialog,
          findsOneWidget,
          reason:
              'Explicit browser field action must open the locked vault dialog',
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Master password'),
          password,
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
        for (
          var i = 0;
          i < 150 && (controller.vault == null || controller.busy);
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(controller.vault, isNotNull, reason: controller.error);
        await tester.pumpAndSettle();
        debugPrint(
          'PASS explicit signed Firefox unlock request opens password dialog',
        );
      }

      await approve('pair');
      await approve('create_group');
      command('groups');
      expect((await next('result'))['passed'], isTrue);
      // Finish on the OTP-bearing login so the extension's normal TOTP action
      // requests a fresh code for that selected account.
      for (final selection in ['fill_second', 'fill_first']) {
        command(selection);
        await next('requested');
        expect((await nextResultWithoutFillApproval())['passed'], isTrue);
        debugPrint('PASS actual signed Firefox dropdown $selection');
      }
      await approve('totp');
      await controller.lock();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      expect(
        find.text('Unlock your vault'),
        findsNothing,
        reason: 'Idle browser polling must never open the unlock dialog',
      );
      command('cache_locked');
      await next('requested');
      expect((await next('result'))['passed'], isTrue);
      await unlockFromBrowserDialog();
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
      command('reconnect');
      expect((await nextResultWithoutFillApproval())['passed'], isTrue);
      await approve('save');
      expect(
        controller.vault!.entries
            .firstWhere((e) => e.username == 'saved-user')
            .groupId,
        controller.vault!.groups
            .firstWhere((g) => g.name == 'Browser logins')
            .id,
      );
      expect(
        controller.vault!.entries.any(
          (e) =>
              e.username == 'saved-user' &&
              e.password == 'Saved-test-password-84!',
        ),
        isTrue,
      );
      await approve('update');
      final updated = controller.vault!.entries.firstWhere(
        (e) => e.id == entryId,
      );
      expect(updated.password, 'Updated-test-password-59!');
      expect(updated.notes, 'Retain this note');
      expect(updated.hasOtp, isTrue);
      await approve('deny_save', deny: true);
      expect(
        controller.vault!.entries.any((entry) => entry.username == 'denied-user'),
        isFalse,
      );
      await controller.lock();
      await tester.pumpAndSettle();
      command('locked');
      await next('requested');
      expect((await next('result'))['passed'], isTrue);
      await unlockFromBrowserDialog();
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
      command('reconnect');
      expect((await nextResultWithoutFillApproval())['passed'], isTrue);
      expect(
        controller.vault!.entries.firstWhere((e) => e.id == entryId).password,
        'Updated-test-password-59!',
      );
      await controller.setBrowserIntegration(
        extension: BrowserExtension.rwPass,
      );
      await tester.pumpAndSettle();
      command('disabled');
      await next('requested');
      expect((await next('result'))['passed'], isTrue);
      command('quit');
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(minutes: 7)),
  );
}
