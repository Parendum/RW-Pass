import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/entry_columns.dart';
import 'package:flutter/gestures.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'otp_integration_test.dart' show OtpCore;
import 'screenshot_fonts.dart';

class _ColumnScreenshotCore extends OtpCore {
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (op == 'entry_strength') {
      return {'empty': false, 'entropy_bits': 121.5, 'quality': 'Excellent'};
    }
    return super.call(op, args);
  }
}

void main() {
  testWidgets(
    'Render desktop entry columns and chooser',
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
      for (final scenario in [('desktop', const Size(1200, 800))]) {
        debugDefaultTargetPlatformOverride = scenario.$1 == 'desktop'
            ? TargetPlatform.linux
            : TargetPlatform.android;
        tester.view.physicalSize = scenario.$2;
        final boundary = GlobalKey();
        final core = _ColumnScreenshotCore()..configured(true);
        (core.data['entries'][0] as Map).addAll({
          'attachment_count': 2,
          'attachment_names': ['backup-codes.txt', 'notes.pdf'],
          'created_at': '2026-01-20T10:00:00Z',
          'modified_at': '2026-10-14T12:00:00Z',
          'expires': true,
          'expires_at': '2027-01-20T10:00:00Z',
          'size_bytes': 2580,
          'background_color': '#70B7AF',
        });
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
              '../artifacts/screenshots/columns-$name.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        await capture('table');
        await tester.tapAt(
          tester.getCenter(find.byKey(const ValueKey('entry-header-title'))),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        await capture('menu');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await tester.tap(find.text('View'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Columns…'));
        await tester.pumpAndSettle();
        await capture('chooser');
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        await c.setEntryColumnLayout(
          c.entryColumnLayout.copyWith(
            visible: {
              EntryColumn.hasAttachments,
              EntryColumn.title,
              EntryColumn.expires,
              EntryColumn.created,
              EntryColumn.modified,
              EntryColumn.size,
              EntryColumn.passwordStrength,
              EntryColumn.backgroundColor,
            },
          ),
        );
        await tester.pumpAndSettle();
        await capture('metadata');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        debugDefaultTargetPlatformOverride = null;
      }
    },
    skip: Platform.environment['UPDATE_SCREENSHOTS'] != 'true',
  );
}
