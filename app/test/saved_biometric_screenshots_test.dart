import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'biometric_presence_test.dart' show vaultPath;
import 'saved_biometric_unlock_test.dart' show UnlockPlatform;
import 'widget_test.dart' show FakeCore;
import 'screenshot_fonts.dart';

void main() {
  testWidgets(
    'Render saved-key scan and password fallback',
    (tester) async {
      await tester.runAsync(() async {
        for (final font in [
          ('Roboto', '/usr/share/fonts/noto/NotoSans-Regular.ttf'),
          ('Ahem', '/usr/share/fonts/noto/NotoSans-Regular.ttf'),
          ('MaterialIcons', await materialIconsFontPath()),
          ('monospace', '/usr/share/fonts/TTF/DejaVuSansMono.ttf'),
        ]) {
          await (FontLoader(font.$1)..addFont(
                Future.value(
                  ByteData.sublistView(await File(font.$2).readAsBytes()),
                ),
              ))
              .load();
        }
      });
      const desktop = MethodChannel('rw_pass/desktop');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(desktop, (_) async => true);
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(desktop, null),
      );
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final scenario in [
        ('desktop', TargetPlatform.linux, const Size(1200, 800)),
        ('mobile', TargetPlatform.android, const Size(390, 844)),
      ]) {
        debugDefaultTargetPlatformOverride = scenario.$2;
        tester.view.physicalSize = scenario.$3;
        SharedPreferences.setMockInitialValues({'lastPath': vaultPath});
        final platform = UnlockPlatform()
          ..keys[vaultPath] = 'fixture-secret'
          ..pendingRead = Completer<String>();
        final c = VaultController(core: FakeCore(), platform: platform);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: RWPassApp(controller: c),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('personal.kdbx'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        Future<void> capture(String name) async {
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            final image =
                await (boundary.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage(pixelRatio: 1.5);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            await Directory('../artifacts/screenshots').create(recursive: true);
            await File(
              '../artifacts/screenshots/saved-biometric-${scenario.$1}-$name.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        await capture('scan');
        await tester.tap(
          find.byKey(const ValueKey('saved-biometric-password')),
        );
        await tester.pumpAndSettle();
        await capture('password');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        debugDefaultTargetPlatformOverride = null;
      }
    },
    skip: Platform.environment['UPDATE_SCREENSHOTS'] != 'true',
  );
}
