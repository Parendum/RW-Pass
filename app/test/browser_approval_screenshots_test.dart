import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/browser_approval_dialog.dart';
import 'package:rw_pass/browser_extension.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/official_browser_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'official_browser_test.dart'
    show BrowserCore, BrowserNoNative, safeEntry;
import 'screenshot_fonts.dart';

void main() {
  testWidgets(
    'Render official browser approval and connection settings',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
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
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 800);
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final core = BrowserCore();
      final c = VaultController(core: core, platform: BrowserNoNative());
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: RWPassApp(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      await c.accept(core.data);
      c.select('entry-one');
      await tester.pumpAndSettle();
      Future<void> capture(String name) async {
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await render.toImage(pixelRatio: 1.5);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory('../artifacts/screenshots').create(recursive: true);
          await File(
            '../artifacts/screenshots/browser-$name.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      for (final kind in ['associate', 'fill', 'save', 'totp']) {
        final active = ValueNotifier(true);
        unawaited(
          showBrowserApprovalDialog(
            tester.element(find.byType(VaultHome)),
            BrowserApproval(
              data: {
                ...core.metadata(),
                'kind': kind,
                'entries': kind == 'fill' || kind == 'totp' ? [safeEntry] : [],
                if (kind == 'totp') 'origin': null,
                if (kind == 'totp') 'submit_origin': null,
              },
              groups: c.vault!.groups,
              active: active,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await capture(kind);
        await tester.tap(find.byKey(const ValueKey('official-browser-deny')));
        await tester.pumpAndSettle();
        active.dispose();
      }
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      final mode = find.byKey(const ValueKey('browser-extension-mode'));
      await tester.scrollUntilVisible(
        mode,
        180,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('browser-settings-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(mode);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Both').last);
      await tester.pumpAndSettle();
      expect(c.browserExtension, BrowserExtension.both);
      await capture('settings');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      debugDefaultTargetPlatformOverride = null;
    },
    skip: Platform.environment['UPDATE_SCREENSHOTS'] != 'true',
  );
}
