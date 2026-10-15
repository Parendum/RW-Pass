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
    'Real Rust vault: create, UI entry, lock, reopen and encrypted persistence',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final directory = await Directory.systemTemp.createTemp(
        'rw-pass-ui-test-',
      );
      final path = '${directory.path}/integration.kdbx';
      final core = NativeVaultCore();
      final controller = VaultController(core: core);
      await tester.pumpWidget(RWPassApp(controller: controller));
      await tester.pumpAndSettle();
      controller.backgroundLock = false;
      expect(
        await controller.unlock(
          path,
          'only-a-disposable-test-passphrase',
          create: true,
          name: 'Integration vault',
        ),
        isTrue,
        reason: controller.error,
      );
      await tester.pumpAndSettle();
      expect(controller.vault!.name, 'Integration vault');
      expect(find.byTooltip('Lock vault'), findsWidgets);
      final desktopAdd = find.byTooltip('New entry');
      final add = desktopAdd.evaluate().isNotEmpty
          ? find.ancestor(
              of: desktopAdd,
              matching: find.byWidgetPredicate(
                (widget) => widget is IconButton && widget.onPressed != null,
              ),
            )
          : find.ancestor(
              of: find.textContaining(RegExp(r'^(New entry|Add)$')),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is ButtonStyleButton && widget.onPressed != null,
              ),
            );
      expect(add, findsOneWidget);
      await tester.tap(add);
      await tester.pumpAndSettle();
      Finder input(String label) => find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == label,
      );
      await tester.enterText(input('Title'), 'UI integration login');
      await tester.enterText(input('Username or email'), 'test@example.org');
      await tester.enterText(input('Password'), 'disposable-login-secret');
      await tester.enterText(input('Website'), 'https://example.org/login');
      await tester.ensureVisible(find.text('Save entry'));
      await tester.tap(find.text('Save entry'));
      await tester.pumpAndSettle();
      // Real crypto work runs on the worker isolate and can outlast a single frame.
      for (var i = 0; controller.busy && i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(controller.error, isNull);
      expect(
        controller.vault!.entries.single.password,
        'disposable-login-secret',
      );
      expect(find.text('UI integration login'), findsWidgets);
      final bytes = await File(path).readAsBytes();
      expect(bytes.take(8), [3, 217, 162, 154, 103, 251, 75, 181]);
      expect(
        String.fromCharCodes(bytes).contains('disposable-login-secret'),
        isFalse,
      );
      await tester.tap(find.byTooltip('Lock vault').first);
      for (var i = 0; controller.busy && i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(controller.vault, isNull);
      expect(find.text('UI integration login'), findsNothing);
      expect((await core.call('status'))['unlocked'], isFalse);
      expect(await controller.unlock(path, 'wrong-passphrase'), isFalse);
      expect(controller.vault, isNull);
      expect(
        await controller.unlock(path, 'only-a-disposable-test-passphrase'),
        isTrue,
        reason: controller.error,
      );
      await tester.pumpAndSettle();
      expect(controller.vault!.entries.single.username, 'test@example.org');
      expect(
        controller.vault!.entries.single.password,
        'disposable-login-secret',
      );
      await controller.lock();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await directory.delete(recursive: true);
    },
  );
}
