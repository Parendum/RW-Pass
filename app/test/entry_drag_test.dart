import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show FakeCore, fixture;

class _EntryCore extends FakeCore {
  bool failMove = false;
  _EntryCore() {
    data = {
      ...fixture(),
      'groups': [
        {'id': 'root', 'name': 'Vault'},
        {'id': 'work', 'name': 'Work', 'parent_id': 'root'},
        {'id': 'personal', 'name': 'Personal', 'parent_id': 'root'},
        {'id': 'nested', 'name': 'Nested', 'parent_id': 'personal'},
      ],
      'entries': [
        for (var i = 1; i <= 6; i++)
          {
            'id': 'entry-$i',
            'group_id': 'work',
            'title': 'Login $i',
            'username': 'secret-user-$i',
            'password': 'secret-password-$i',
            'url': 'https://private-$i.example.test',
            'notes': 'secret-notes-$i',
            'icon_id': i,
          },
      ],
    };
  }
  List<String> inGroup(String group) => List<Map<String, dynamic>>.from(
    data['entries'],
  ).where((e) => e['group_id'] == group).map((e) => e['id'] as String).toList();

  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (op != 'move_entries') return super.call(op, args);
    requests.add(op);
    arguments.add(Map<String, dynamic>.from(args));
    if (failMove) throw StateError('Entries could not be moved');
    final ids = List<String>.from(args['ids']);
    data = {
      ...data,
      'entries': [
        for (final item in List<Map<String, dynamic>>.from(data['entries']))
          {...item, if (ids.contains(item['id'])) 'group_id': args['group_id']},
      ],
    };
    return data;
  }
}

Finder key(String name) => find.byKey(ValueKey(name));
Finder row(int i) => key('entry-entry-$i');

void entryTest(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(
      name,
      body,
      variant: const TargetPlatformVariant({TargetPlatform.linux}),
    );

Future<(_EntryCore, VaultController)> mount(
  WidgetTester tester, {
  int zoom = 100,
}) async {
  SharedPreferences.setMockInitialValues({'desktopUiScalePercent': zoom});
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final core = _EntryCore();
  final controller = VaultController(core: core);
  await tester.pumpWidget(RWPassApp(controller: controller));
  await tester.pumpAndSettle();
  await controller.accept(core.data);
  controller.selectGroup('work');
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  return (core, controller);
}

bool selected(WidgetTester tester, int id) =>
    tester
        .widget<Material>(
          find.descendant(of: row(id), matching: find.byType(Material)).first,
        )
        .color ==
    const Color(0xff365556);

Future<void> modifiedClick(
  WidgetTester tester,
  int id,
  LogicalKeyboardKey modifier,
) async {
  await tester.sendKeyDownEvent(modifier);
  await tester.tap(row(id));
  await tester.sendKeyUpEvent(modifier);
  await tester.pumpAndSettle();
}

Future<TestGesture> hover(
  WidgetTester tester,
  int entry,
  String group, {
  int zone = 0,
}) async {
  final gesture = await tester.startGesture(tester.getCenter(row(entry)));
  await gesture.moveBy(const Offset(-22, 0));
  await tester.pump();
  final target = tester.getRect(key('group-$group'));
  await gesture.moveTo(
    Offset(
      target.center.dx,
      zone < 0
          ? target.top + 2
          : zone > 0
          ? target.bottom - 2
          : target.center.dy,
    ),
  );
  await tester.pump(const Duration(milliseconds: 60));
  return gesture;
}

Future<void> drop(
  WidgetTester tester,
  int entry,
  String group, {
  int zone = 0,
}) async {
  final gesture = await hover(tester, entry, group, zone: zone);
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, (call) async {
          if (call.method == 'hasUnlockSecret') return false;
          if (call.method.endsWith('Status')) return {'available': false};
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, null);
  });

  for (final zoom in [100, 125]) {
    entryTest(
      'Single entry center drop saves and stays in source view at $zoom%',
      (tester) async {
        final (core, c) = await mount(tester, zoom: zoom);
        Finder count(String id, int value) => find.descendant(
          of: key('group-$id'),
          matching: find.text('$value'),
        );
        expect(count('work', 6), findsOneWidget);
        expect(count('personal', 0), findsOneWidget);
        final gesture = await hover(tester, 1, 'personal');
        expect(key('entry-drop-inside-personal'), findsOneWidget);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(core.inGroup('personal'), ['entry-1']);
        expect(count('work', 5), findsOneWidget);
        expect(count('personal', 1), findsOneWidget);
        expect(core.requests.where((r) => r == 'move_entries').length, 1);
        expect(core.requests.where((r) => r == 'save').length, 1);
        expect(c.groupId, 'work');
        expect(c.selectedId, isNull);
        expect(row(1), findsNothing);
        expect(row(2), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
    entryTest('Ctrl multi-selection drags together at $zoom%', (tester) async {
      final (core, c) = await mount(tester, zoom: zoom);
      await tester.tap(row(1));
      await tester.pumpAndSettle();
      await modifiedClick(tester, 3, LogicalKeyboardKey.controlLeft);
      expect(selected(tester, 1), isTrue);
      expect(selected(tester, 3), isTrue);
      await drop(tester, 1, 'personal');
      expect(core.inGroup('personal'), ['entry-1', 'entry-3']);
      expect(c.groupId, 'work');
      expect(row(1), findsNothing);
      expect(row(3), findsNothing);
      await tester.tap(row(2));
      await tester.pumpAndSettle();
      final dynamic payload = tester
          .widget<Draggable>(key('entry-drag-entry-2'))
          .data;
      expect(payload.ids, ['entry-2']); // No hidden moved IDs remain selected.
    });
  }

  entryTest(
    'Ctrl/Cmd toggle once, Shift ranges, keyboard ranges and normal click collapse',
    (tester) async {
      final (_, c) = await mount(tester);
      await tester.tap(row(2));
      await tester.pumpAndSettle();
      await modifiedClick(tester, 4, LogicalKeyboardKey.metaLeft);
      expect(selected(tester, 2), isTrue);
      expect(selected(tester, 4), isTrue);
      await modifiedClick(tester, 4, LogicalKeyboardKey.metaLeft);
      expect(selected(tester, 2), isTrue);
      expect(selected(tester, 4), isFalse);
      await modifiedClick(tester, 6, LogicalKeyboardKey.shiftLeft);
      expect(
        [
          for (var i = 1; i <= 6; i++)
            if (selected(tester, i)) i,
        ],
        [4, 5, 6],
      );
      await tester.tap(row(5));
      await tester.pumpAndSettle();
      expect(
        [
          for (var i = 1; i <= 6; i++)
            if (selected(tester, i)) i,
        ],
        [5],
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(selected(tester, 4), isTrue);
      expect(selected(tester, 5), isTrue);
      expect(c.selectedId, 'entry-4');
    },
  );

  entryTest(
    'Select-all preview shows at most four titles and count, payload contains IDs only',
    (tester) async {
      await mount(tester);
      await tester.tap(row(1));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      final dynamic payload = tester
          .widget<Draggable>(key('entry-drag-entry-1'))
          .data;
      expect(payload.ids, [for (var i = 1; i <= 6; i++) 'entry-$i']);
      expect(() => payload.password, throwsNoSuchMethodError);
      expect(() => payload.username, throwsNoSuchMethodError);
      final gesture = await hover(tester, 1, 'personal');
      final texts = tester
          .widgetList<Text>(
            find.descendant(
              of: key('entry-drag-preview'),
              matching: find.byType(Text),
            ),
          )
          .map((w) => w.data)
          .toList();
      expect(texts, [
        'Login 1',
        'Login 2',
        'Login 3',
        'Login 4',
        '+ 2 entries',
      ]);
      expect(texts.join(' '), isNot(contains('secret-')));
      expect(texts.join(' '), isNot(contains('example.test')));
      await gesture.cancel();
      await tester.pumpAndSettle();
    },
  );

  entryTest(
    'Entry drops reject insertion strips, same group and All entries, root accepts center',
    (tester) async {
      final (core, _) = await mount(tester);
      await drop(tester, 1, 'personal', zone: -1);
      await drop(tester, 1, 'personal', zone: 1);
      await drop(tester, 1, 'work');
      var gesture = await hover(tester, 1, 'personal', zone: -1);
      expect(key('entry-drop-inside-personal'), findsNothing);
      await gesture.moveTo(tester.getCenter(find.text('All entries')));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(core.requests.where((r) => r == 'move_entries'), isEmpty);
      gesture = await hover(tester, 1, 'root', zone: -1);
      await gesture.moveTo(tester.getCenter(key('group-root')));
      await tester.pump();
      expect(key('entry-drop-inside-root'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(core.inGroup('root'), ['entry-1']);
    },
  );

  entryTest(
    'Entry drag expands hovered destination and keeps search after moving',
    (tester) async {
      final (core, c) = await mount(tester);
      await tester.tap(key('group-toggle-personal'));
      await tester.pumpAndSettle();
      expect(key('group-nested'), findsNothing);
      c.search('Login');
      await tester.pump();
      final gesture = await hover(tester, 1, 'personal');
      await tester.pump(const Duration(milliseconds: 550));
      expect(key('group-nested'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(core.inGroup('personal'), ['entry-1']);
      expect(c.groupId, 'work');
      expect(c.query, 'Login');
      expect(
        row(1),
        findsOneWidget,
      ); // Global search can still show moved entries.
    },
  );

  entryTest(
    'View changes clear selection and external selection updates highlight',
    (tester) async {
      final (_, c) = await mount(tester);
      await tester.tap(row(1));
      await tester.pumpAndSettle();
      await modifiedClick(tester, 2, LogicalKeyboardKey.controlLeft);
      c.select('entry-5');
      await tester.pump();
      expect(selected(tester, 5), isTrue);
      expect(selected(tester, 1), isFalse);
      c.selectGroup(null);
      await tester.pump();
      expect([
        for (var i = 1; i <= 6; i++) selected(tester, i),
      ], everyElement(false));
      await tester.tap(row(2));
      await tester.pumpAndSettle();
      c.search('Login');
      await tester.pump();
      expect(selected(tester, 2), isFalse);
    },
  );

  entryTest(
    'Busy and locked/reopened vault invalidate held entry drag and show move failures',
    (tester) async {
      final (core, c) = await mount(tester);
      var gesture = await hover(tester, 1, 'personal');
      final pending = Completer<void>();
      final operation = c.run(() => pending.future);
      await tester.pump();
      expect(key('entry-drag-entry-1'), findsNothing);
      pending.complete();
      await operation;
      await tester.pump();
      await gesture.moveTo(tester.getCenter(key('group-personal')));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(core.inGroup('personal'), isEmpty);
      gesture = await hover(tester, 1, 'personal');
      await c.lock();
      await tester.pump();
      await c.accept(core.data);
      c.selectGroup('work');
      await tester.pumpAndSettle();
      await gesture.moveTo(tester.getCenter(key('group-personal')));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(core.inGroup('personal'), isEmpty);
      core.failMove = true;
      await drop(tester, 1, 'personal');
      expect(find.textContaining('Entries could not be moved'), findsWidgets);
      expect(core.inGroup('work').length, 6);
      expect(tester.takeException(), isNull);
    },
  );
  entryTest(
    'Multi-selection disables single-entry actions and resets revealed password',
    (tester) async {
      final (_, c) = await mount(tester);
      await tester.tap(row(1));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(find.text('secret-password-1'), findsOneWidget);
      await modifiedClick(tester, 2, LogicalKeyboardKey.controlLeft);
      expect(find.text('2 entries selected'), findsOneWidget);
      expect(find.text('secret-password-1'), findsNothing);
      expect(find.byTooltip('Show password'), findsNothing);
      final editButtons = tester.widgetList<IconButton>(
        find.byWidgetPredicate(
          (w) => w is IconButton && w.tooltip == 'Edit entry',
        ),
      );
      expect(editButtons, isNotEmpty);
      expect(editButtons.every((b) => b.onPressed == null), isTrue);
      await modifiedClick(tester, 2, LogicalKeyboardKey.controlLeft);
      expect(
        c.selectedId,
        'entry-2',
      ); // Keyboard current can differ from selection.
      expect(find.text('Login 1'), findsWidgets);
      expect(find.byTooltip('Show password'), findsOneWidget);
      expect(find.text('secret-password-1'), findsNothing);
      await modifiedClick(tester, 1, LogicalKeyboardKey.controlLeft);
      expect(c.selectedId, isNull);
      expect(find.byTooltip('Show password'), findsNothing);
      expect(
        tester
            .widgetList<IconButton>(
              find.byWidgetPredicate(
                (w) => w is IconButton && w.tooltip == 'Edit entry',
              ),
            )
            .every((b) => b.onPressed == null),
        isTrue,
      );
    },
  );
  entryTest(
    'Entry edge scrolling reuses bounded hover scrolling and stops outside tree',
    (tester) async {
      final (core, c) = await mount(tester);
      core.data = {
        ...core.data,
        'groups': [
          ...List<Map<String, dynamic>>.from(core.data['groups']),
          for (var i = 0; i < 40; i++)
            {'id': 'extra-$i', 'name': 'Extra $i', 'parent_id': 'root'},
        ],
      };
      await c.accept(core.data);
      await tester.pumpAndSettle();
      final tree = tester.getRect(key('desktop-tree'));
      final scroll = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: key('desktop-tree'),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      final gesture = await tester.startGesture(tester.getCenter(row(1)));
      await gesture.moveBy(const Offset(-22, 0));
      await tester.pump();
      await gesture.moveTo(Offset(tree.center.dx, tree.bottom - 10));
      await tester.pump(const Duration(milliseconds: 400));
      expect(scroll.pixels, greaterThan(0));
      await gesture.moveTo(Offset(tree.right + 100, tree.bottom - 10));
      await tester.pump();
      final stopped = scroll.pixels;
      await tester.pump(const Duration(milliseconds: 400));
      expect(scroll.pixels, stopped);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(core.inGroup('work').length, 6);
      expect(core.requests.where((r) => r == 'move_entries'), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  entryTest('Double-click after multi-selection edits only the clicked entry', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(row(1));
    await tester.pumpAndSettle();
    await modifiedClick(tester, 2, LogicalKeyboardKey.controlLeft);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(row(2));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(row(2));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    final title = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(TextField, 'Login 2'),
    );
    expect(title, findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
