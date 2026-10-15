import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'widget_test.dart' show FakeCore;
import 'screenshot_fonts.dart';

void main() {
  testWidgets(
    'Render disposable desktop and mobile showcase screenshots',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformService.channel,
        (call) async {
          if (call.method == 'hasUnlockSecret') return false;
          if (call.method.endsWith('Status')) return {'available': false};
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformService.channel,
          null,
        ),
      );
      await tester.runAsync(() async {
        final font = FontLoader('Roboto')
          ..addFont(
            Future.value(
              ByteData.sublistView(
                await File(
                  '/usr/share/fonts/noto/NotoSans-Regular.ttf',
                ).readAsBytes(),
              ),
            ),
          );
        await font.load();
        final icons = FontLoader('MaterialIcons')
          ..addFont(
            Future.value(
              ByteData.sublistView(
                await File(await materialIconsFontPath()).readAsBytes(),
              ),
            ),
          );
        await icons.load();
        final mono = FontLoader('monospace')
          ..addFont(
            Future.value(
              ByteData.sublistView(
                await File(
                  '/usr/share/fonts/TTF/DejaVuSansMono.ttf',
                ).readAsBytes(),
              ),
            ),
          );
        await mono.load();
      });
      final core = FakeCore();
      core.data = {
        'name': 'Personal vault',
        'path': '/tmp/disposable-showcase.kdbx',
        'groups': [
          {'id': 'root', 'name': 'Personal vault', 'icon_id': 48},
          {
            'id': 'personal',
            'name': 'Personal',
            'parent_id': 'root',
            'icon_id': 60,
          },
          {'id': 'work', 'name': 'Work', 'parent_id': 'root', 'icon_id': 3},
          {
            'id': 'finance',
            'name': 'Finance',
            'parent_id': 'personal',
            'icon_id': 37,
          },
          {
            'id': 'travel',
            'name': 'Travel',
            'parent_id': 'personal',
            'icon_id': 1,
          },
          {
            'id': 'team',
            'name': 'Team accounts',
            'parent_id': 'work',
            'icon_id': 9,
          },
        ],
        'entries': [
          {
            'id': 'email',
            'icon_id': 19,
            'title': 'Proton Mail',
            'username': 'alex@example.test',
            'password': 'showcase-only',
            'url': 'https://mail.proton.me',
            'notes':
                'Personal email account.\nRecovery codes are stored in my offline backup.',
            'group_id': 'personal',
          },
          {
            'id': 'github',
            'icon_id': 59,
            'title': 'GitHub',
            'username': 'alex-dev',
            'password': 'showcase-only',
            'url': 'https://github.com',
            'notes': '',
            'group_id': 'work',
          },
          {
            'id': 'icloud',
            'icon_id': 64,
            'title': 'iCloud',
            'username': 'alex@example.com',
            'password': 'showcase-only',
            'url': 'https://icloud.com',
            'notes': '',
            'group_id': 'personal',
          },
          {
            'id': 'bank',
            'icon_id': 37,
            'title': 'Everyday banking',
            'username': 'alex.morgan',
            'password': 'showcase-only',
            'url': 'https://bank.example.com',
            'notes': '',
            'group_id': 'finance',
          },
          {
            'id': 'notion',
            'icon_id': 44,
            'title': 'Notion',
            'username': 'alex@work.example',
            'password': 'showcase-only',
            'url': 'https://notion.so',
            'notes': '',
            'group_id': 'work',
          },
          {
            'id': 'train',
            'icon_id': 1,
            'title': 'Train tickets',
            'username': 'alex@example.com',
            'password': 'showcase-only',
            'url': 'https://travel.example.com',
            'notes': '',
            'group_id': 'travel',
          },
          for (var index = 1; index <= 18; index++)
            {
              'id': 'service-$index',
              'title': 'Service ${index.toString().padLeft(2, '0')}',
              'username': 'alex@example.com',
              'password': 'showcase-only',
              'url': 'https://service$index.example.com/account',
              'notes': index.isEven ? 'Team account' : '',
              'group_id': 'team',
              'icon_id': index.isEven ? 1 : 3,
            },
        ],
      };
      final c = VaultController(core: core);
      final boundaryKey = GlobalKey();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 960);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: RWPassApp(controller: c),
        ),
      );
      // Asset decoding runs outside the fake clock; wait for branding before
      // capturing the first frame rather than recording an empty placeholder.
      await tester.runAsync(
        () => precacheImage(
          const AssetImage('assets/branding/vault-core.png'),
          boundaryKey.currentContext!,
        ),
      );
      await tester.pumpAndSettle();
      Future<void> capture(String name) async {
        await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1.5);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory('../artifacts/screenshots').create(recursive: true);
          await File(
            '../artifacts/screenshots/$name.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      await capture('desktop-welcome');
      await c.accept(core.data);
      c.select('email');
      await tester.pumpAndSettle();
      await capture('desktop-vault');
      c.select(null);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await capture('mobile-vault');
      c.select('email');
      await tester.pumpAndSettle();
      await capture('mobile-entry');
      expect(tester.takeException(), isNull);
      await c.lock();
    },
    skip: Platform.environment['UPDATE_SCREENSHOTS'] != 'true',
  );
}
