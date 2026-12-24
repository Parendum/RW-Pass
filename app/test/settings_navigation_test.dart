import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:rw_pass/browser_extension.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_scale_test.dart' show NoNativePlatform;
import 'widget_test.dart' show FakeCore;

Finder get tabs => find.byKey(const ValueKey('settings-tabs'));
Finder page(String name) => find.byKey(ValueKey('settings-page-$name'));
Finder tab(String label) =>
    find.descendant(of: tabs, matching: find.text(label));
List<String?> tabLabels(WidgetTester tester) => tester
    .widgetList<Tab>(find.descendant(of: tabs, matching: find.byType(Tab)))
    .map((widget) => widget.text)
    .toList();

Future<void> chooseTab(WidgetTester tester, String label) async {
  await tester.ensureVisible(tab(label));
  await tester.pumpAndSettle();
  await tester.tap(tab(label));
  await tester.pumpAndSettle();
}

Future<VaultController> openSettings(
  WidgetTester tester, {
  required Size size,
  int scale = 100,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({'desktopUiScalePercent': scale});
  final c = VaultController(core: FakeCore(), platform: NoNativePlatform());
  await tester.pumpWidget(RWPassApp(controller: c));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Settings'));
  await tester.tap(find.text('Settings'));
  await tester.pumpAndSettle();
  return c;
}

Finder field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const window = MethodChannel('rw_pass/desktop');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(window, (_) async => true);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(window, null);
  });

  for (final scale in [85, 125]) {
    testWidgets(
      'Desktop settings separate appearance, security, sync and browser at $scale%',
      (tester) async {
        PackageInfo.setMockInitialValues(
          appName: 'RW Pass',
          packageName: 'wang.ruiz.rw_pass',
          version: '2.7.4',
          buildNumber: '42',
          buildSignature: '',
        );
        await openSettings(tester, size: const Size(1200, 800), scale: scale);
        final version = find.text('RW Pass 2.7.4 (build 42)').hitTestable();
        expect(version, findsOneWidget);
        expect(tabLabels(tester), [
          'General',
          'Security',
          'Sync',
          'Browser',
          'MCP',
        ]);
        expect(page('general').hitTestable(), findsOneWidget);
        expect(find.text('Interface size'), findsOneWidget);
        expect(find.byKey(const ValueKey('close-to-tray')), findsOneWidget);
        expect(find.text('Lock after inactivity'), findsNothing);
        await chooseTab(tester, 'Security');
        expect(page('security').hitTestable(), findsOneWidget);
        expect(find.text('Lock after inactivity'), findsOneWidget);
        expect(find.byKey(const ValueKey('desktop-ui-scale')), findsNothing);
        expect(find.byKey(const ValueKey('close-to-tray')), findsNothing);
        await tester.scrollUntilVisible(
          find.text('Clipboard'),
          160,
          scrollable: find
              .descendant(
                of: page('security'),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Clipboard').hitTestable(), findsOneWidget);
        await chooseTab(tester, 'Sync');
        expect(field('Server host'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('browser-extension-mode')),
          findsNothing,
        );
        await chooseTab(tester, 'Browser');
        expect(version, findsOneWidget);
        expect(page('browser').hitTestable(), findsOneWidget);
        expect(find.text('Allow browser integration'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('browser-extension-mode')),
          findsOneWidget,
        );
        expect(
          find.text('Publish this vault to system autofill'),
          findsNothing,
        );
        await chooseTab(tester, 'MCP');
        expect(find.text('Enable local MCP server'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: const TargetPlatformVariant({TargetPlatform.linux}),
    );
  }

  testWidgets(
    'Narrow desktop keeps all desktop sections and close action usable at 125%',
    (tester) async {
      await openSettings(tester, size: const Size(650, 460), scale: 125);
      expect(tabLabels(tester), [
        'General',
        'Security',
        'Sync',
        'Browser',
        'MCP',
      ]);
      for (final label in ['Security', 'Sync', 'Browser', 'MCP', 'General']) {
        await chooseTab(tester, label);
        expect(page(label.toLowerCase()).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(tabs, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  for (final width in [320.0, 390.0]) {
    testWidgets(
      'Phone settings keep system autofill separate from browser at width $width',
      (tester) async {
        await openSettings(tester, size: Size(width, 844), scale: 125);
        expect(tabLabels(tester), ['Security', 'Sync', 'Autofill']);
        expect(page('security').hitTestable(), findsOneWidget);
        expect(find.text('Interface size'), findsNothing);
        expect(find.byKey(const ValueKey('close-to-tray')), findsNothing);
        await chooseTab(tester, 'Sync');
        await tester.enterText(field('Server host'), 'phone.example.invalid');
        await chooseTab(tester, 'Autofill');
        expect(page('autofill').hitTestable(), findsOneWidget);
        expect(
          find.text('Publish this vault to system autofill'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('browser-extension-mode')),
          findsNothing,
        );
        await chooseTab(tester, 'Sync');
        expect(
          tester.widget<TextField>(field('Server host')).controller!.text,
          'phone.example.invalid',
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: const TargetPlatformVariant({TargetPlatform.android}),
    );
  }

  testWidgets(
    'Values survive switching sections and save to their existing preferences',
    (tester) async {
      final c = await openSettings(tester, size: const Size(1200, 800));
      await tester.tap(find.byKey(const ValueKey('close-to-tray')));
      await tester.pumpAndSettle();
      expect(c.closeToTray, isFalse);
      await chooseTab(tester, 'Security');
      await tester.tap(find.text('5 minutes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('10 minutes').last);
      await tester.pumpAndSettle();
      await chooseTab(tester, 'Sync');
      await tester.enterText(field('Server host'), 'settings.example.invalid');
      await tester.enterText(field('SSH username'), 'fixture-user');
      await chooseTab(tester, 'Browser');
      await tester.tap(find.byKey(const ValueKey('browser-extension-mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Both').last);
      await tester.pumpAndSettle();
      await chooseTab(tester, 'Sync');
      expect(
        tester.widget<TextField>(field('Server host')).controller!.text,
        'settings.example.invalid',
      );
      await tester.tap(find.text('Save settings'));
      await tester.pumpAndSettle();
      expect(tabs, findsNothing);
      expect(c.preferences!.getBool('closeToTray'), isFalse);
      expect(c.preferences!.getInt('lockMinutes'), 10);
      expect(c.preferences!.getString('browserExtension'), 'both');
      expect(c.browserEnabled, isFalse);
      expect(
        (jsonDecode(c.preferences!.getString('sftp')!) as Map)['host'],
        'settings.example.invalid',
      );
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(page('general').hitTestable(), findsOneWidget);
      await chooseTab(tester, 'Security');
      expect(find.text('10 minutes'), findsOneWidget);
      await chooseTab(tester, 'Browser');
      expect(c.browserExtension, BrowserExtension.both);
      expect(find.text('Both'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );
}
