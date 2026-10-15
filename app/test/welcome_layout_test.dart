import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'widget_test.dart' show FakeCore;

Finder button(String label) => find.widgetWithText(TextButton, label);

void expectVisible(WidgetTester tester, Finder finder, Size viewport) {
  final rect = tester.getRect(finder);
  expect(rect.left, greaterThanOrEqualTo(0));
  expect(rect.top, greaterThanOrEqualTo(0));
  expect(rect.right, lessThanOrEqualTo(viewport.width));
  expect(rect.bottom, lessThanOrEqualTo(viewport.height));
  expect(finder.hitTestable(), findsOneWidget);
}

Future<VaultController> mount(
  WidgetTester tester,
  Size size, {
  int scale = 100,
  bool savedVault = false,
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  SharedPreferences.setMockInitialValues({
    'desktopUiScalePercent': scale,
    if (savedVault) 'lastPath': '/tmp/welcome-layout-fixture.kdbx',
  });
  final controller = VaultController(core: FakeCore());
  await tester.pumpWidget(RWPassApp(controller: controller));
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
  });
  return controller;
}

void main() {
  const desktopChannel = MethodChannel('rw_pass/desktop');
  final nativeCalls = <MethodCall>[];
  setUp(() {
    nativeCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, (call) async {
          if (call.method == 'biometricStatus') {
            return {'available': true, 'label': 'Touch ID'};
          }
          if (call.method == 'hasUnlockSecret') return true;
          if (call.method.endsWith('Status')) return {'available': false};
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(desktopChannel, (call) async {
          nativeCalls.add(call);
          return true;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(desktopChannel, null);
  });

  for (final scenario in [
    (size: const Size(800, 600), scale: 100, saved: false),
    (size: const Size(738, 600), scale: 100, saved: false),
    (size: const Size(650, 460), scale: 100, saved: true),
    (size: const Size(800, 600), scale: 125, saved: true),
    (size: const Size(650, 460), scale: 125, saved: true),
    (size: const Size(320, 300), scale: 125, saved: true),
    (size: const Size(1200, 800), scale: 100, saved: true),
    (size: const Size(1200, 460), scale: 100, saved: true),
  ]) {
    testWidgets(
      'Desktop welcome actions stay visible at ${scenario.size}, ${scenario.scale}%',
      (tester) async {
        await mount(
          tester,
          scenario.size,
          scale: scenario.scale,
          savedVault: scenario.saved,
        );
        expect(tester.takeException(), isNull);
        expectVisible(tester, button('Settings'), scenario.size);
        expectVisible(tester, button('Quit RW Pass'), scenario.size);
        if (scenario.size.width >= 900) {
          expect(
            tester.getTopLeft(button('Settings')).dx,
            greaterThanOrEqualTo(scenario.size.width * 5 / 11),
          );
        }
        if (!scenario.saved) {
          expectVisible(
            tester,
            find.widgetWithText(FilledButton, 'Create a new vault'),
            scenario.size,
          );
          expectVisible(
            tester,
            find.widgetWithText(OutlinedButton, 'Open or import a .kdbx file'),
            scenario.size,
          );
        }
      },
      variant: const TargetPlatformVariant({TargetPlatform.macOS}),
    );
  }

  testWidgets(
    'Welcome footer opens Settings and quits through the desktop channel',
    (tester) async {
      final c = await mount(tester, const Size(738, 600));
      await tester.tap(button('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Interface size'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.tap(button('Quit RW Pass'));
      await tester.pumpAndSettle();
      expect(nativeCalls.where((call) => call.method == 'quit'), hasLength(1));
      expect(c.vault, isNull);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );

  testWidgets(
    'Short welcome scrolls saved vault, biometric and errors above its footer',
    (tester) async {
      const size = Size(650, 460);
      final c = await mount(
        tester,
        size,
        scale: 125,
        savedVault: true,
        textScale: 1.5,
      );
      await c.run(() async => throw StateError('Fixture welcome error'));
      await tester.pumpAndSettle();
      final scroll = find.byType(SingleChildScrollView).first;
      await tester.scrollUntilVisible(
        find.textContaining('Fixture welcome error'),
        100,
        scrollable: find.descendant(
          of: scroll,
          matching: find.byType(Scrollable),
        ),
      );
      expectVisible(tester, find.textContaining('Fixture welcome error'), size);
      expectVisible(tester, button('Settings'), size);
      expectVisible(tester, button('Quit RW Pass'), size);
      await tester.ensureVisible(find.text('Unlock with Touch ID'));
      expect(find.text('Unlock with Touch ID').hitTestable(), findsOneWidget);
      await tester.ensureVisible(find.text('welcome-layout-fixture.kdbx'));
      expect(
        find.text('welcome-layout-fixture.kdbx').hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );

  for (final size in [const Size(390, 667), const Size(320, 568)]) {
    testWidgets('Mobile welcome remains scrollable at $size without Quit', (
      tester,
    ) async {
      await mount(tester, size, savedVault: true);
      expect(find.text('Quit RW Pass'), findsNothing);
      await tester.ensureVisible(button('Settings'));
      expectVisible(tester, button('Settings'), size);
      await tester.ensureVisible(find.text('Create a new vault'));
      expect(find.text('Create a new vault').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: const TargetPlatformVariant({TargetPlatform.android}));
  }
}
