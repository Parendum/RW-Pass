import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_scale_test.dart' show NoNativePlatform;
import 'settings_navigation_test.dart' show openSettings, chooseTab;
import 'widget_test.dart' show FakeCore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const desktop = MethodChannel('rw_pass/desktop');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(desktop, (_) async => true);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(desktop, null);
  });

  for (final width in [320.0, 1200.0]) {
    testWidgets('Automatic sync switches persist at width $width', (
      tester,
    ) async {
      final c = await openSettings(tester, size: Size(width, 844));
      await chooseTab(tester, 'Sync');
      final scrollable = find
          .descendant(
            of: find.byKey(const ValueKey('sftp-settings-scroll')),
            matching: find.byType(Scrollable),
          )
          .first;
      for (final id in ['sync-on-unlock', 'sync-after-save']) {
        final control = find.byKey(ValueKey(id));
        await tester.scrollUntilVisible(control, 160, scrollable: scrollable);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(control).value, isTrue);
        await tester.tap(control);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(control).value, isFalse);
      }
      await tester.tap(find.text('Save settings'));
      await tester.pumpAndSettle();
      expect(c.preferences!.getBool('syncOnUnlock'), isFalse);
      expect(c.preferences!.getBool('syncAfterSave'), isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'Sync notice keeps vault usable with settings and dismiss at $width',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        SharedPreferences.setMockInitialValues({});
        final core = FakeCore();
        final c = VaultController(core: core, platform: NoNativePlatform());
        await tester.pumpWidget(RWPassApp(controller: c));
        await tester.pumpAndSettle();
        await c.accept(core.data);
        c.syncNotice =
            'Your local changes are saved. The server is unavailable; retry sync when connected.';
        c.search('');
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('sync-notice')), findsOneWidget);
        expect(find.text('Retry sync'), findsOneWidget);
        expect(c.vault, isNotNull);
        await tester.tap(find.text('Sync settings'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('sftp-settings-scroll')).hitTestable(),
          findsOneWidget,
        );
        await tester.tap(find.text('Close'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Dismiss'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('sync-notice')), findsNothing);
        expect(c.vault, isNotNull);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
