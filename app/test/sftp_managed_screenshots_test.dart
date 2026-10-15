import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/main.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import 'sftp_managed_test.dart'
    show SftpUiController, SftpTestCore, endpoint, scrollToPublicKey;
import 'screenshot_fonts.dart';

void main() {
  testWidgets(
    'Render managed SSH key setup on desktop and phone',
    (tester) async {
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
        ('desktop', const Size(1200, 900)),
        ('mobile', const Size(390, 844)),
      ]) {
        debugDefaultTargetPlatformOverride = scenario.$1 == 'desktop'
            ? TargetPlatform.linux
            : TargetPlatform.android;
        tester.view.physicalSize = scenario.$2;
        SharedPreferences.setMockInitialValues({
          'sftp': jsonEncode({...endpoint, 'auth_method': 'managed_key'}),
        });
        final c = SftpUiController(SftpTestCore());
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: RWPassApp(controller: c),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Settings'));
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sync'));
        await tester.pumpAndSettle();
        await scrollToPublicKey(tester);
        final scrollable = find
            .descendant(
              of: find.byKey(const ValueKey('sftp-settings-scroll')),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('sftp-auth-method')),
          -100,
          scrollable: scrollable,
        );
        final position = tester.state<ScrollableState>(scrollable).position;
        position.jumpTo(
          (position.pixels - 12).clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await render.toImage(pixelRatio: 1.5);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory('../artifacts/screenshots').create(recursive: true);
          await File(
            '../artifacts/screenshots/sftp-managed-${scenario.$1}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        debugDefaultTargetPlatformOverride = null;
      }
    },
    skip: !const bool.fromEnvironment('RW_SCREENSHOTS') || !Platform.isLinux,
  );
}
