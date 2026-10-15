import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'otp_integration_test.dart' show OtpCore;
import 'screenshot_fonts.dart';

void main() {
  testWidgets(
    'Render OTP entry and setup on desktop and phone',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(PlatformService.channel, (call) async {
            if (call.method == 'hasUnlockSecret') return false;
            if (call.method.endsWith('Status')) return {'available': false};
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(PlatformService.channel, null),
      );
      await tester.runAsync(() async {
        for (final pair in [
          ('Roboto', '/usr/share/fonts/noto/NotoSans-Regular.ttf'),
          ('Ahem', '/usr/share/fonts/noto/NotoSans-Regular.ttf'),
          ('MaterialIcons', await materialIconsFontPath()),
          ('monospace', '/usr/share/fonts/TTF/DejaVuSansMono.ttf'),
        ]) {
          await (FontLoader(pair.$1)..addFont(
                Future.value(
                  ByteData.sublistView(await File(pair.$2).readAsBytes()),
                ),
              ))
              .load();
        }
      });
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final scenario in [
        ('desktop', const Size(1200, 800)),
        ('mobile', const Size(390, 844)),
      ]) {
        debugDefaultTargetPlatformOverride = scenario.$1 == 'desktop'
            ? TargetPlatform.linux
            : TargetPlatform.android;
        tester.view.physicalSize = scenario.$2;
        final boundary = GlobalKey();
        final core = OtpCore()..configured(true);
        final c = VaultController(core: core);
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: RWPassApp(controller: c),
          ),
        );
        await tester.pumpAndSettle();
        await c.accept(core.data);
        c.select('one');
        await tester.pumpAndSettle();
        if (scenario.$1 == 'mobile') {
          await tester.ensureVisible(find.text('Edit one-time code'));
        }
        await tester.pumpAndSettle();
        Future<void> capture(String name) async {
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            final render =
                boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await render.toImage(pixelRatio: 1.5);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            await Directory('../artifacts/screenshots').create(recursive: true);
            await File(
              '../artifacts/screenshots/otp-$name.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        await capture('${scenario.$1}-entry');
        if (scenario.$1 == 'desktop') {
          await tester.tap(find.text('Entry'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Set up TOTP…'));
        } else {
          await tester.tap(find.text('Edit one-time code'));
        }
        await tester.pumpAndSettle();
        await capture('${scenario.$1}-setup');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        debugDefaultTargetPlatformOverride = null;
      }
    },
    skip: Platform.environment['UPDATE_SCREENSHOTS'] != 'true',
  );
}
