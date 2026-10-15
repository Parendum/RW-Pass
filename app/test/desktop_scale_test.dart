import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/desktop_scale.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'widget_test.dart' show FakeCore;

class NoNativePlatform extends PlatformService {
  @override
  Future<T?> invoke<T>(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async => null;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final scale in [.85, 1.25]) {
    testWidgets('Whole interface geometry and dialog pointers at $scale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final zoom = ValueNotifier(scale);
      addTearDown(zoom.dispose);
      MediaQueryData? observed;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => ListenableBuilder(
            listenable: zoom,
            child: child,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(1.4),
                viewInsets: const EdgeInsets.only(bottom: 120),
              ),
              child: DesktopScale(
                scale: zoom.value,
                enabled: true,
                child: child!,
              ),
            ),
          ),
          home: Builder(
            builder: (context) {
              observed = MediaQuery.of(context);
              return Scaffold(
                body: Padding(
                  padding: const EdgeInsets.only(left: 300, top: 80),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      key: const ValueKey('control'),
                      width: 200,
                      height: 80,
                      child: FilledButton(
                        onPressed: () => showDialog<void>(
                          context: context,
                          builder: (context) => AlertDialog(
                            content: const SizedBox(
                              key: ValueKey('dialog-content'),
                              width: 240,
                              height: 120,
                              child: Text('Scaled dialog'),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context),
                                child: const Text('Close dialog'),
                              ),
                            ],
                          ),
                        ),
                        child: const Text('Open dialog'),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final control = find.byKey(const ValueKey('control'));
      expect(tester.getRect(control).width, closeTo(200 * scale, .01));
      expect(tester.getRect(control).height, closeTo(80 * scale, .01));
      expect(tester.getTopLeft(control).dx, closeTo(300 * scale, .01));
      expect(observed!.size.width, closeTo(1200 / scale, .01));
      expect(observed!.viewInsets.bottom, closeTo(120 / scale, .01));
      expect(observed!.devicePixelRatio, scale);
      expect(observed!.textScaler.scale(20), 28);

      final rect = tester.getRect(control);
      await tester.tapAt(
        scale < 1
            ? rect.centerLeft + const Offset(4, 0)
            : rect.centerRight - const Offset(4, 0),
      );
      await tester.pumpAndSettle();
      final content = find.byKey(const ValueKey('dialog-content'));
      expect(content, findsOneWidget);
      expect(
        tester.getRect(content).width,
        closeTo(tester.getSize(content).width * scale, .01),
      );
      // Changing zoom must preserve the open Navigator route and pointer map.
      zoom.value = scale == .85 ? 1.25 : .85;
      await tester.pumpAndSettle();
      expect(content, findsOneWidget);
      expect(
        tester.getRect(content).width,
        closeTo(tester.getSize(content).width * zoom.value, .01),
      );
      await tester.tapAt(tester.getCenter(find.text('Close dialog')));
      await tester.pumpAndSettle();
      expect(content, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Mobile ignores a saved desktop interface size', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({'desktopUiScalePercent': 85});
    final controller = VaultController(
      core: FakeCore(),
      platform: NoNativePlatform(),
    );
    await tester.pumpWidget(RWPassApp(controller: controller));
    await tester.pumpAndSettle();
    final scale = tester.widget<DesktopScale>(find.byType(DesktopScale));
    expect(scale.enabled, isFalse);
    expect(controller.desktopUiScalePercent, 85);
    await tester.ensureVisible(find.text('Settings'));
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Interface size'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'Desktop settings persist live zoom and reset without losing route',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = VaultController(
        core: FakeCore(),
        platform: NoNativePlatform(),
      );
      await tester.pumpWidget(RWPassApp(controller: controller));
      await tester.pumpAndSettle();
      expect(controller.desktopUiScalePercent, 100);
      await tester.ensureVisible(find.text('Settings'));
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('desktop-ui-scale')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('85%').last);
      await tester.pumpAndSettle();
      expect(controller.desktopUiScalePercent, 85);
      expect(controller.preferences!.getInt('desktopUiScalePercent'), 85);
      expect(find.text('Settings'), findsWidgets);
      expect(tester.widget<DesktopScale>(find.byType(DesktopScale)).scale, .85);
      await tester.tap(find.text('Reset to 100%'));
      await tester.pumpAndSettle();
      expect(controller.preferences!.getInt('desktopUiScalePercent'), 100);
      expect(tester.widget<DesktopScale>(find.byType(DesktopScale)).scale, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    },
  );

  test(
    'Saved zoom survives controller recreation and invalid values are bounded',
    () async {
      final first = VaultController(
        core: FakeCore(),
        platform: NoNativePlatform(),
      );
      await first.initialize();
      await first.setDesktopUiScale(125);
      first.dispose();
      final next = VaultController(
        core: FakeCore(),
        platform: NoNativePlatform(),
      );
      await next.initialize();
      expect(next.desktopUiScalePercent, 125);
      await next.setDesktopUiScale(1000);
      expect(next.desktopUiScalePercent, 150);
      await next.setDesktopUiScale(-10);
      expect(next.desktopUiScalePercent, 75);
      next.dispose();
    },
  );
  test(
    'Desktop pane sizes survive restart and reject invalid values',
    () async {
      final first = VaultController(
        core: FakeCore(),
        platform: NoNativePlatform(),
      );
      await first.initialize();
      await first.setDesktopPaneSizes(treeWidth: 312, propertiesHeight: 275);
      first.dispose();
      final next = VaultController(
        core: FakeCore(),
        platform: NoNativePlatform(),
      );
      await next.initialize();
      expect(next.desktopTreeWidth, 312);
      expect(next.desktopPropertiesHeight, 275);
      await next.setDesktopPaneSizes(
        treeWidth: -1,
        propertiesHeight: double.nan,
      );
      expect(next.desktopTreeWidth, 140);
      expect(next.desktopPropertiesHeight, 210);
      await next.setDesktopPaneSizes(treeWidth: 10000, propertiesHeight: 10000);
      expect(next.desktopTreeWidth, 480);
      expect(next.desktopPropertiesHeight, 1200);
      next.dispose();
    },
  );
}
