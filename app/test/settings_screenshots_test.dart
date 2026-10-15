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

import 'desktop_scale_test.dart' show NoNativePlatform;
import 'settings_navigation_test.dart' show chooseTab;
import 'widget_test.dart' show FakeCore;
import 'screenshot_fonts.dart';

void main() {
  testWidgets(
    'Render organized Settings on desktop and phone',
    (tester) async {
      await tester.runAsync(() async {
        for (final font in [
          ('Roboto', '/usr/share/fonts/noto/NotoSans-Regular.ttf'),
          ('Ahem', '/usr/share/fonts/noto/NotoSans-Regular.ttf'),
          ('monospace', '/usr/share/fonts/TTF/DejaVuSansMono.ttf'),
          ('MaterialIcons', await materialIconsFontPath()),
        ]) {
          await (FontLoader(font.$1)..addFont(
                Future.value(
                  ByteData.sublistView(await File(font.$2).readAsBytes()),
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
        (
          'desktop',
          TargetPlatform.linux,
          const Size(1200, 800),
          ['General', 'Security', 'Sync', 'Browser'],
        ),
        (
          'mobile',
          TargetPlatform.android,
          const Size(390, 844),
          ['Sync', 'Autofill'],
        ),
      ]) {
        debugDefaultTargetPlatformOverride = scenario.$2;
        tester.view.physicalSize = scenario.$3;
        SharedPreferences.setMockInitialValues({});
        final c = VaultController(
          core: FakeCore(),
          platform: NoNativePlatform(),
        );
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
              '../artifacts/screenshots/settings-${scenario.$1}-$name.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        for (final section in scenario.$4) {
          await chooseTab(tester, section);
          await capture(section.toLowerCase());
          if (section == 'Security' || section == 'Sync') {
            await tester.scrollUntilVisible(
              find.text(
                section == 'Security' ? 'Clipboard' : 'Save connection & sync',
              ),
              140,
              scrollable: find
                  .descendant(
                    of: find.byKey(
                      ValueKey('settings-page-${section.toLowerCase()}'),
                    ),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            await tester.pumpAndSettle();
            await capture('${section.toLowerCase()}-scrolled');
          }
        }
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        await c.accept(FakeCore().data);
        c.syncNotice =
            'Changes saved locally. The server is unavailable; retry sync when connected.';
        c.search('');
        await tester.pumpAndSettle();
        await capture('sync-notice');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        debugDefaultTargetPlatformOverride = null;
      }
    },
    skip: Platform.environment['UPDATE_SCREENSHOTS'] != 'true',
  );
}
