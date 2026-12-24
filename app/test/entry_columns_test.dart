import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/entry_columns.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/otp_widgets.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'otp_integration_test.dart' show OtpCore;
import 'widget_test.dart' show fixture;

Finder key(String name) => find.byKey(ValueKey(name));
Finder header(EntryColumn column) => key('entry-header-${column.name}');
Finder cell(String id, EntryColumn column) =>
    key('entry-cell-$id-${column.name}');

void columnTest(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(
      name,
      body,
      variant: const TargetPlatformVariant({TargetPlatform.linux}),
    );

String? clipboard;

Future<(OtpCore, VaultController)> mount(
  WidgetTester tester, {
  int zoom = 100,
  Size size = const Size(1200, 800),
}) async {
  SharedPreferences.setMockInitialValues({'desktopUiScalePercent': zoom});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final core = OtpCore()
    ..data = {
      ...fixture(),
      'groups': [
        {'id': 'root', 'name': 'Personal vault'},
        {'id': 'work', 'name': 'Work', 'parent_id': 'root'},
      ],
      'entries': [
        {
          ...fixture()['entries'][0],
          'id': 'one',
          'title': 'Alpha',
          'username': 'z-user',
          'otp': {'configured': true, 'valid': true},
        },
        {
          ...fixture()['entries'][0],
          'id': 'two',
          'title': 'Zulu',
          'username': 'a-user',
          'password': 'another-private-secret',
          'otp': {'configured': false, 'valid': false},
        },
        {
          ...fixture()['entries'][0],
          'id': 'three',
          'title': 'Beta',
          'username': 'm-user',
          'otp': {
            'configured': true,
            'valid': false,
            'error': 'Invalid test configuration',
          },
        },
      ],
    };
  final c = VaultController(core: core);
  await tester.pumpWidget(RWPassApp(controller: c));
  await tester.pumpAndSettle();
  await c.accept(core.data);
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  return (core, c);
}

Future<void> headerMenu(
  WidgetTester tester, [
  EntryColumn column = EntryColumn.title,
]) async {
  await tester.tapAt(
    tester.getCenter(header(column)),
    buttons: kSecondaryMouseButton,
  );
  await tester.pumpAndSettle();
  expect(key('column-menu-title'), findsOneWidget);
}

Future<void> chooseColumns(WidgetTester tester) async {
  await tester.tap(find.byTooltip('View menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Columns…'));
  await tester.pumpAndSettle();
  expect(find.text('Columns'), findsOneWidget);
}

Future<void> toggleMenu(WidgetTester tester, EntryColumn column) async {
  await headerMenu(tester);
  await tester.tap(key('column-menu-${column.name}'));
  await tester.pumpAndSettle();
}

Future<void> dragHeader(
  WidgetTester tester,
  EntryColumn source,
  EntryColumn target, {
  bool after = false,
}) async {
  final rect = tester.getRect(header(target));
  final gesture = await tester.startGesture(tester.getCenter(header(source)));
  await gesture.moveBy(const Offset(22, 0));
  await tester.pump();
  await gesture.moveTo(
    Offset(rect.left + rect.width * (after ? .75 : .25), rect.center.dy),
  );
  await tester.pump();
  await gesture.up();
  await tester.pumpAndSettle();
}

Future<void> doubleClick(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pump(const Duration(milliseconds: 70));
  await tester.tap(target);
  await tester.pumpAndSettle();
}

List<String> rowOrder(WidgetTester tester) {
  final ids = ['one', 'two', 'three'];
  ids.sort(
    (a, b) => tester
        .getTopLeft(key('entry-$a'))
        .dy
        .compareTo(tester.getTopLeft(key('entry-$b')).dy),
  );
  return ids;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    clipboard = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, (call) async {
          if (call.method == 'hasUnlockSecret') return false;
          if (call.method.endsWith('Status')) return {'available': false};
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = call.arguments['text'];
          }
          if (call.method == 'Clipboard.getData') return {'text': clipboard};
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  columnTest(
    'Default attachment and TOTP indicators precede title; OTP icons reflect configuration',
    (tester) async {
      final (_, c) = await mount(tester);
      expect(c.entryColumnLayout.visible, {
        EntryColumn.hasAttachments,
        EntryColumn.otp,
        EntryColumn.mcp,
        EntryColumn.title,
        EntryColumn.username,
        EntryColumn.url,
        EntryColumn.notes,
        EntryColumn.modified,
      });
      expect(
        tester.getRect(header(EntryColumn.otp)).left,
        lessThan(tester.getRect(header(EntryColumn.title)).left),
      );
      expect(tester.getSize(header(EntryColumn.otp)).width, 40);
      expect(key('entry-otp-one'), findsOneWidget);
      expect(key('entry-otp-two'), findsNothing);
      expect(key('entry-otp-three'), findsOneWidget);
      expect(tester.widget<Icon>(key('entry-otp-one')).icon, Icons.access_time);
      expect(
        tester.widget<Icon>(key('entry-otp-three')).icon,
        Icons.timer_off_outlined,
      );
      expect(tester.takeException(), isNull);
    },
  );

  columnTest(
    'Double-click on OTP cell copies fresh code without opening entry editor',
    (tester) async {
      final (core, _) = await mount(tester);
      await doubleClick(tester, cell('one', EntryColumn.otp));
      expect(clipboard, matches(RegExp(r'^\d{6}$')));
      expect(core.requests, contains('otp_code'));
      expect(find.text('Edit entry'), findsNothing);
      expect(find.byType(OtpSetupDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  columnTest(
    'Double-click unset or invalid OTP cell opens setup without editing entry',
    (tester) async {
      await mount(tester);
      for (final id in ['two', 'three']) {
        await doubleClick(tester, cell(id, EntryColumn.otp));
        expect(find.byType(OtpSetupDialog), findsOneWidget);
        expect(find.text('Edit entry'), findsNothing);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      }
    },
  );

  columnTest(
    'Header checked menu toggles password and group columns without revealing secrets',
    (tester) async {
      await mount(tester);
      await headerMenu(tester);
      expect(
        find
            .descendant(
              of: key('column-menu-otp'),
              matching: find.byIcon(Icons.check),
            )
            .evaluate()
            .isNotEmpty,
        isTrue,
      );
      expect(
        find
            .descendant(
              of: key('column-menu-password'),
              matching: find.byIcon(Icons.check),
            )
            .evaluate()
            .isNotEmpty,
        isFalse,
      );
      await tester.tap(key('column-menu-password'));
      await tester.pumpAndSettle();
      expect(header(EntryColumn.password), findsOneWidget);
      expect(
        find.descendant(
          of: cell('one', EntryColumn.password),
          matching: find.text('••••••••'),
        ),
        findsOneWidget,
      );
      expect(find.text('private-password'), findsNothing);
      expect(find.text('another-private-secret'), findsNothing);
      await toggleMenu(tester, EntryColumn.group);
      await toggleMenu(tester, EntryColumn.groupPath);
      expect(
        find.descendant(
          of: cell('one', EntryColumn.group),
          matching: find.text('Work'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: cell('one', EntryColumn.groupPath),
          matching: find.text('Personal vault / Work'),
        ),
        findsOneWidget,
      );
      await toggleMenu(tester, EntryColumn.password);
      expect(header(EntryColumn.password), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  columnTest('Last visible header cannot be hidden from menu or chooser', (
    tester,
  ) async {
    final (_, c) = await mount(tester);
    for (final column in [
      EntryColumn.hasAttachments,
      EntryColumn.modified,
      EntryColumn.otp,
      EntryColumn.mcp,
      EntryColumn.username,
      EntryColumn.url,
      EntryColumn.notes,
    ]) {
      await toggleMenu(tester, column);
    }
    expect(c.entryColumnLayout.visible, {EntryColumn.title});
    await headerMenu(tester);
    final last = tester.widget<PopupMenuItem<Object>>(key('column-menu-title'));
    expect(
      find.descendant(
        of: key('column-menu-title'),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );
    expect(last.enabled, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await chooseColumns(tester);
    expect(
      tester.widget<CheckboxListTile>(key('column-check-title')).onChanged,
      isNull,
    );
    expect(
      tester.widget<CheckboxListTile>(key('column-check-username')).onChanged,
      isNotNull,
    );
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(header(EntryColumn.title), findsOneWidget);
  });

  for (final zoom in [100, 125]) {
    columnTest(
      'Header pointer halves reorder and keep sort identity at $zoom%',
      (tester) async {
        final (_, c) = await mount(tester, zoom: zoom);
        await tester.tap(header(EntryColumn.username));
        await tester.pumpAndSettle();
        expect(rowOrder(tester), ['two', 'three', 'one']);
        await dragHeader(tester, EntryColumn.username, EntryColumn.otp);
        expect(c.entryColumnLayout.order.indexOf(EntryColumn.username), 1);
        expect(rowOrder(tester), ['two', 'three', 'one']);
        expect(
          tester.getRect(header(EntryColumn.username)).left,
          lessThan(tester.getRect(header(EntryColumn.otp)).left),
        );
        await dragHeader(
          tester,
          EntryColumn.username,
          EntryColumn.title,
          after: true,
        );
        final visible = c.entryColumnLayout.order
            .where(c.entryColumnLayout.visible.contains)
            .toList();
        expect(visible.take(5), [
          EntryColumn.hasAttachments,
          EntryColumn.otp,
          EntryColumn.mcp,
          EntryColumn.title,
          EntryColumn.username,
        ]);
        expect(rowOrder(tester), ['two', 'three', 'one']);
        await tester.tap(header(EntryColumn.username));
        await tester.pumpAndSettle();
        expect(rowOrder(tester), ['one', 'three', 'two']);
        expect(tester.takeException(), isNull);
      },
    );

    columnTest(
      'Resize updates logical widths and fit/reset restores them at $zoom%',
      (tester) async {
        final (_, c) = await mount(tester, zoom: zoom);
        final original = tester.getRect(header(EntryColumn.title)).width;
        final gesture = await tester.startGesture(
          tester.getCenter(key('entry-resize-title')),
        );
        await gesture.moveBy(const Offset(22, 0));
        await tester.pump();
        final started = tester.getRect(header(EntryColumn.title)).width;
        await gesture.moveBy(const Offset(60, 0));
        await tester.pump();
        expect(
          tester.getRect(header(EntryColumn.title)).width,
          closeTo(started + 60, 1),
        );
        await gesture.up();
        await tester.pumpAndSettle();
        expect(
          c.entryColumnLayout.widths[EntryColumn.title],
          closeTo(
            tester.getRect(header(EntryColumn.title)).width / (zoom / 100),
            1,
          ),
        );
        await headerMenu(tester);
        await tester.tap(find.text('Fit to window'));
        await tester.pumpAndSettle();
        expect(c.entryColumnLayout.widths, isEmpty);
        expect(
          tester.getRect(header(EntryColumn.title)).width,
          closeTo(original, 1),
        );
        await toggleMenu(tester, EntryColumn.username);
        await headerMenu(tester);
        await tester.tap(find.text('Reset to defaults'));
        await tester.pumpAndSettle();
        expect(
          c.entryColumnLayout.toJson(),
          EntryColumnLayout.defaults().toJson(),
        );
      },
    );
  }

  columnTest(
    'Columns chooser applies checkbox/order changes and Cancel leaves layout untouched',
    (tester) async {
      final (_, c) = await mount(tester);
      final original = c.entryColumnLayout.toJson();
      await chooseColumns(tester);
      await tester.tap(key('column-check-password'));
      for (var i = 0; i < 3; i++) {
        await tester.tap(key('column-up-title'));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(
        tester.getRect(key('column-option-title')).top,
        lessThan(tester.getRect(key('column-option-otp')).top),
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.entryColumnLayout.toJson(), original);
      expect(header(EntryColumn.password), findsNothing);
      await chooseColumns(tester);
      await tester.tap(key('column-check-password'));
      for (var i = 0; i < 3; i++) {
        await tester.tap(key('column-up-title'));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(c.entryColumnLayout.order.first, EntryColumn.title);
      expect(c.entryColumnLayout.visible, contains(EntryColumn.password));
      expect(header(EntryColumn.password), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  columnTest('Columns chooser remains usable in a compact desktop window', (
    tester,
  ) async {
    final (_, c) = await mount(tester, size: const Size(650, 460));
    await chooseColumns(tester);
    expect(tester.takeException(), isNull);
    final scrollable = find
        .descendant(
          of: find.byType(ReorderableListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      key('column-check-groupPath'),
      70,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(key('column-check-groupPath'));
    await tester.pumpAndSettle();
    await tester.tap(key('column-check-groupPath'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(c.entryColumnLayout.visible, contains(EntryColumn.groupPath));
    expect(header(EntryColumn.groupPath), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
