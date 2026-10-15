import 'dart:io';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/password_generator.dart';
import 'package:rw_pass/vault_controller.dart';

void main() {
  testWidgets(
    'Real Rust generator drives uncapped strength and passphrase labels',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 850);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      late VaultController controller;
      await tester.runAsync(() async {
        controller = VaultController(core: NativeVaultCore());
      });
      addTearDown(controller.dispose);
      late Completer<Map<String, dynamic>> pending;
      late Map<String, dynamic> request;
      Future<Map<String, dynamic>> completeNativeRequest() async {
        final result = (await tester.runAsync(
          () => controller
              .generatePassword(request)
              .timeout(const Duration(seconds: 15)),
        ))!;
        pending.complete(result);
        await tester.pumpAndSettle();
        return result;
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PasswordGenerator(
              initialOptions: const {'length': 50},
              generate: (options) {
                request = options;
                pending = Completer<Map<String, dynamic>>();
                return pending.future;
              },
              onCopy: (_) async {},
            ),
          ),
        ),
      );
      final password = await completeNativeRequest();
      expect(password['characters'], 50);
      expect(password['entropy_bits'], greaterThan(100));
      expect(password['quality'], 'Excellent');
      expect(find.text('Password quality: Excellent'), findsOneWidget);
      expect(
        find.text(
          'Estimated entropy: ${(password['entropy_bits'] as num).toStringAsFixed(2)} bit',
        ),
        findsOneWidget,
      );
      final output = tester.widget<TextField>(
        find.byKey(const ValueKey('generator-output')),
      );
      expect(output.controller!.text, password['password']);
      await tester.tap(find.byKey(const ValueKey('generator-tab-passphrase')));
      await tester.pump();
      final phrase = await completeNativeRequest();
      expect(phrase['entropy_bits'], closeTo(90.47, .01));
      expect(find.text('Password quality: Good'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: Platform.environment['RW_PASS_CORE_LIBRARY'] == null,
  );
}
