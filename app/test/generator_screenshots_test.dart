import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/password_generator.dart';
import 'screenshot_fonts.dart';

void main() {
  testWidgets(
    'Render password and passphrase generator on desktop and phone',
    (tester) async {
      await tester.runAsync(() async {
        for (final pair in [
          ('Roboto', '/usr/share/fonts/noto/NotoSans-Regular.ttf'),
          ('Ahem', '/usr/share/fonts/noto/NotoSans-Regular.ttf'),
          ('MaterialIcons', await materialIconsFontPath()),
          ('monospace', '/usr/share/fonts/TTF/DejaVuSansMono.ttf'),
        ]) {
          final loader = FontLoader(pair.$1)
            ..addFont(
              Future.value(
                ByteData.sublistView(await File(pair.$2).readAsBytes()),
              ),
            );
          await loader.load();
        }
      });
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final boundaryKey = GlobalKey();
      for (final scenario in [
        ('generator-desktop', const Size(1440, 960), 'password'),
        ('generator-passphrase', const Size(1440, 960), 'passphrase'),
        ('generator-mobile', const Size(390, 844), 'password'),
        ('generator-mobile-passphrase', const Size(390, 844), 'passphrase'),
      ]) {
        tester.view.physicalSize = scenario.$2;
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                body: PasswordGenerator(
                  key: ValueKey(scenario.$1),
                  generate: (options) async {
                    final phrase = options['mode'] == 'passphrase';
                    final password = phrase
                        ? 'acorn bamboo canyon dragon fabric harbor velvet'
                        : r'ZhK#iDU~H$jxQW`#xSHXtS&i&okVion&qA5`ytH3tZZQC9fJb2';
                    return {
                      'password': password,
                      'entropy_bits': phrase ? 90.47 : 283.33,
                      'quality': phrase ? 'Good' : 'Excellent',
                      'characters': password.length,
                    };
                  },
                  onCopy: (_) async {},
                  initialOptions: {
                    'mode': scenario.$3,
                    'length': 50,
                    'advanced': true,
                    'character_groups': [
                      'uppercase',
                      'lowercase',
                      'digits',
                      'logograms',
                    ],
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1.5);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory('../artifacts/screenshots').create(recursive: true);
          await File(
            '../artifacts/screenshots/${scenario.$1}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: Platform.environment['UPDATE_SCREENSHOTS'] != 'true',
  );
}
