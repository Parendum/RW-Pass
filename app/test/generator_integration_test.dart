import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/password_generator.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';

import 'widget_test.dart' show FakeCore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, (call) async {
          if (call.method == 'hasUnlockSecret') return false;
          if (call.method.endsWith('Status')) return {'available': false};
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, null);
  });

  test(
    'Generator preferences survive restart without output or unknown fields',
    () async {
      final core = FakeCore();
      final controller = VaultController(core: core);
      await controller.initialize();
      final options = <String, dynamic>{
        'mode': 'passphrase',
        'length': 50,
        'word_count': 7,
        'separator': '-',
        'word_case': 'title',
        'character_groups': ['uppercase', 'digits'],
        'advanced': true,
        'basic_symbols': false,
        'exclude_similar': true,
        'ensure_each_group': true,
        'additional_chars': 'é',
        'excluded_chars': 'O0',
        'password': 'must-never-be-persisted',
        'entropy_bits': 100,
        'unknown': 'not-an-option',
      };
      controller.rememberGeneratorOptions(options);
      (options['character_groups'] as List).add('braces');
      await Future<void>.delayed(Duration.zero);
      final saved =
          jsonDecode(controller.preferences!.getString('generatorOptions')!)
              as Map;
      expect(saved.containsKey('password'), isFalse);
      expect(saved.containsKey('entropy_bits'), isFalse);
      expect(saved.containsKey('unknown'), isFalse);
      expect(saved['character_groups'], ['uppercase', 'digits']);
      final restarted = VaultController(core: FakeCore());
      await restarted.initialize();
      expect(restarted.generatorOptions, saved);
      final response = await controller.generatePassword(
        controller.generatorOptions,
      );
      expect(response['password'], 'Generated!Strong8');
      expect(core.requests.last, 'generate');
      expect(core.arguments.last['word_case'], 'title');
      expect(controller.busy, isFalse);
      restarted.dispose();
      controller.dispose();
    },
  );

  test('Malformed generator preferences do not block initialization', () async {
    SharedPreferences.setMockInitialValues({'generatorOptions': '{invalid'});
    final controller = VaultController(core: FakeCore());
    await controller.initialize();
    expect(controller.generatorOptions, isEmpty);
    controller.dispose();
  });

  testWidgets(
    'Toolbar and entry editor share generator; only Use password replaces the field',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 850);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final core = FakeCore();
      final controller = VaultController(core: core);
      await tester.pumpWidget(RWPassApp(controller: controller));
      await tester.pumpAndSettle();
      await controller.accept(core.data);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Password generator'));
      await tester.pumpAndSettle();
      expect(find.byType(PasswordGenerator), findsOneWidget);
      expect(find.text('Use password'), findsNothing);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('New entry'));
      await tester.pumpAndSettle();
      final passwordField = find.widgetWithText(TextField, 'Password');
      await tester.enterText(passwordField, 'keep-until-accepted');
      await tester.tap(find.text('Generate strong password'));
      await tester.pumpAndSettle();
      expect(find.byType(PasswordGenerator), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(passwordField).controller!.text,
        'keep-until-accepted',
      );
      await tester.tap(find.text('Generate strong password'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use password'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(passwordField).controller!.text,
        'Generated!Strong8',
      );
      expect(core.requests.where((op) => op == 'upsert_entry'), isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );
}
