import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show FakeCore, fixture;

class _GroupCore extends FakeCore {
  bool failMove = false;

  _GroupCore() {
    data = {
      ...fixture(),
      'groups': [
        {'id': 'root', 'name': 'Vault'},
        {'id': 'bravo', 'name': 'Bravo', 'parent_id': 'root'},
        {'id': 'zulu', 'name': 'Zulu', 'parent_id': 'bravo'},
        {'id': 'echo', 'name': 'echo', 'parent_id': 'bravo'},
        {'id': 'alpha', 'name': 'alpha', 'parent_id': 'root'},
        {'id': 'charlie', 'name': 'Charlie', 'parent_id': 'root'},
      ],
    };
  }

  List<Map<String, dynamic>> get groups =>
      List<Map<String, dynamic>>.from(data['groups']);

  List<String> children(String id) => groups
      .where((g) => g['parent_id'] == id)
      .map((g) => g['id'] as String)
      .toList();

  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (op != 'move_group' && op != 'sort_groups') return super.call(op, args);
    requests.add(op);
    arguments.add(Map<String, dynamic>.from(args));
    if (failMove) throw StateError('Group order could not be saved');
    final items = groups.map((g) => Map<String, dynamic>.from(g)).toList();
    final byId = {for (final g in items) g['id'] as String: g};
    final children = <String, List<String>>{};
    for (final g in items) {
      if (g['parent_id'] != null) {
        children.putIfAbsent(g['parent_id'], () => []).add(g['id']);
      }
    }
    if (op == 'move_group') {
      final id = args['id'] as String, parent = args['parent_id'] as String;
      final oldParent = byId[id]!['parent_id'] as String;
      final destination = children.putIfAbsent(parent, () => []);
      var slot = args['index'] as int? ?? destination.length;
      final oldSlot = destination.indexOf(id);
      if (parent == oldParent && slot > oldSlot) slot--;
      children[oldParent]!.remove(id);
      destination.insert(slot, id);
      byId[id]!['parent_id'] = parent;
    } else {
      void sort(String id) {
        final nested = children[id];
        if (nested == null) return;
        nested.sort((a, b) {
          final order = (byId[a]!['name'] as String).toLowerCase().compareTo(
            (byId[b]!['name'] as String).toLowerCase(),
          );
          return args['descending'] == true ? -order : order;
        });
        for (final child in nested) {
          sort(child);
        }
      }

      sort(args['id']);
    }
    final ordered = <Map<String, dynamic>>[];
    void visit(String id) {
      ordered.add(byId[id]!);
      for (final child in children[id] ?? <String>[]) {
        visit(child);
      }
    }

    visit('root');
    data = {...data, 'groups': ordered};
    return data;
  }
}

Finder key(String name) => find.byKey(ValueKey(name));

void groupTest(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(
      name,
      body,
      variant: const TargetPlatformVariant({TargetPlatform.linux}),
    );

Future<(_GroupCore, VaultController)> mount(
  WidgetTester tester, {
  int zoom = 100,
}) async {
  SharedPreferences.setMockInitialValues({'desktopUiScalePercent': zoom});
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final core = _GroupCore();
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

Future<TestGesture> hover(
  WidgetTester tester,
  String source,
  String target, {
  int zone = 0,
}) async {
  final start = tester.getRect(key('group-$source')).center;
  final rect = tester.getRect(key('group-$target'));
  final end = Offset(
    rect.center.dx,
    zone < 0
        ? rect.top + 2
        : zone > 0
        ? rect.bottom - 2
        : rect.center.dy,
  );
  final gesture = await tester.startGesture(start);
  await gesture.moveBy(const Offset(22, 0));
  await tester.pump();
  await gesture.moveTo(end);
  await tester.pump(const Duration(milliseconds: 60));
  return gesture;
}

Future<void> drop(
  WidgetTester tester,
  String source,
  String target, {
  int zone = 0,
}) async {
  final gesture = await hover(tester, source, target, zone: zone);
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
    groupTest('Group insertion cues and persisted ordering at $zoom% zoom', (
      tester,
    ) async {
      final (core, c) = await mount(tester, zoom: zoom);
      c.selectGroup('alpha');
      await tester.pump();
      final gesture = await hover(tester, 'charlie', 'bravo', zone: -1);
      expect(key('group-drop-before-bravo'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(core.children('root'), ['charlie', 'bravo', 'alpha']);
      expect(core.arguments[core.requests.indexOf('move_group')]['index'], 0);
      expect(c.groupId, 'alpha');
      expect(core.requests, contains('save'));
      final after = await hover(tester, 'charlie', 'alpha', zone: 1);
      expect(key('group-drop-after-alpha'), findsOneWidget);
      await after.up();
      await tester.pumpAndSettle();
      expect(core.children('root'), ['bravo', 'alpha', 'charlie']);
      expect(tester.takeException(), isNull);
    });
  }

  groupTest('Invalid row edge can become a valid center without re-entering', (
    tester,
  ) async {
    final (core, _) = await mount(tester);
    var gesture = await hover(tester, 'alpha', 'root', zone: -1);
    expect(key('group-drop-before-root'), findsNothing);
    await gesture.moveTo(tester.getCenter(key('group-root')));
    await tester.pump();
    expect(key('group-drop-inside-root'), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(core.children('root'), ['bravo', 'charlie', 'alpha']);
    gesture = await hover(tester, 'charlie', 'alpha', zone: -1);
    expect(key('group-drop-before-alpha'), findsNothing);
    await gesture.moveTo(tester.getCenter(key('group-alpha')));
    await tester.pump();
    expect(key('group-drop-inside-alpha'), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(core.children('alpha'), ['charlie']);
  });

  groupTest('Edge scrolling stops as soon as the pointer leaves the tree', (
    tester,
  ) async {
    final (core, c) = await mount(tester);
    core.data = {
      ...core.data,
      'groups': [
        ...core.groups,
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
    final gesture = await tester.startGesture(
      tester.getCenter(key('group-alpha')),
    );
    await gesture.moveBy(const Offset(22, 0));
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
    expect(core.requests.where((r) => r == 'move_group'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  groupTest(
    'Center drop reparents and appends without changing selection or expansion',
    (tester) async {
      final (core, c) = await mount(tester);
      c.selectGroup('bravo');
      await tester.pump();
      final gesture = await hover(tester, 'alpha', 'bravo');
      expect(key('group-drop-inside-bravo'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(core.children('bravo'), ['zulu', 'echo', 'alpha']);
      expect(c.groupId, 'bravo');
      expect(key('group-alpha'), findsOneWidget);
      expect(
        tester.getRect(key('group-alpha')).top,
        greaterThan(tester.getRect(key('group-echo')).top),
      );
      await drop(tester, 'alpha', 'root');
      expect(core.children('root'), ['bravo', 'charlie', 'alpha']);
    },
  );

  groupTest('Root, All entries, cycles, self and no-op drops are protected', (
    tester,
  ) async {
    final (core, _) = await mount(tester);
    expect(key('group-drag-root'), findsNothing);
    expect(key('group-drop-target-root'), findsOneWidget);
    await drop(tester, 'bravo', 'echo'); // A descendant cannot be its parent.
    await drop(tester, 'bravo', 'bravo');
    await drop(tester, 'alpha', 'root', zone: -1); // No root siblings.
    await drop(
      tester,
      'alpha',
      'charlie',
      zone: -1,
    ); // Already immediately before.
    final gesture = await tester.startGesture(
      tester.getCenter(key('group-alpha')),
    );
    await gesture.moveBy(const Offset(22, 0));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.text('All entries')));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(core.requests.where((r) => r == 'move_group'), isEmpty);
    expect(core.children('root'), ['bravo', 'alpha', 'charlie']);
  });

  groupTest('Collapsed valid center target expands after hover', (
    tester,
  ) async {
    final (core, _) = await mount(tester);
    await tester.tap(key('group-toggle-bravo'));
    await tester.pumpAndSettle();
    expect(key('group-echo'), findsNothing);
    final gesture = await hover(tester, 'alpha', 'bravo');
    await tester.pump(const Duration(milliseconds: 550));
    expect(key('group-echo'), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(core.children('bravo'), ['zulu', 'echo', 'alpha']);
  });

  groupTest('Busy and locked vaults cannot complete an existing drag', (
    tester,
  ) async {
    final (core, c) = await mount(tester);
    final pending = Completer<void>();
    final operation = c.run(() => pending.future);
    await tester.pump();
    expect(key('group-drag-alpha'), findsNothing);
    pending.complete();
    await operation;
    await tester.pumpAndSettle();
    final interrupted = await hover(tester, 'alpha', 'bravo');
    final duringDrag = Completer<void>();
    final busy = c.run(() => duringDrag.future);
    await tester.pump();
    duringDrag.complete();
    await busy;
    await tester.pump();
    await interrupted.moveTo(
      tester.getCenter(key('group-bravo')) + const Offset(1, 0),
    );
    await interrupted.up();
    await tester.pumpAndSettle();
    expect(core.requests.where((r) => r == 'move_group'), isEmpty);
    final gesture = await hover(tester, 'alpha', 'bravo');
    await c.lock();
    await tester.pump();
    // A held drag from the previous vault session must not act after reopen.
    await c.accept(core.data);
    await tester.pumpAndSettle();
    await gesture.moveTo(
      tester.getCenter(key('group-bravo')) + const Offset(1, 0),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(core.requests.where((r) => r == 'move_group'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  groupTest(
    'Tree sort shortcuts recurse and do not sort from entry-table focus',
    (tester) async {
      final (core, _) = await mount(tester);
      await tester.tap(key('group-root'));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(core.children('root'), ['alpha', 'bravo', 'charlie']);
      expect(core.children('bravo'), ['echo', 'zulu']);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(core.children('root'), ['charlie', 'bravo', 'alpha']);
      expect(core.children('bravo'), ['zulu', 'echo']);
      final count = core.requests.where((r) => r == 'sort_groups').length;
      await tester.tap(find.byType(TextField).first);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(core.requests.where((r) => r == 'sort_groups').length, count);
    },
  );

  groupTest(
    'Sort menus appear only for parents and failed moves show their error',
    (tester) async {
      final (core, _) = await mount(tester);
      await tester.tap(key('group-root'));
      await tester.pump();
      await tester.tap(find.byTooltip('Group menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sort A–Z'));
      await tester.pumpAndSettle();
      expect(core.children('root').first, 'alpha');
      await tester.tapAt(
        tester.getCenter(key('group-bravo')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sort Z–A'));
      await tester.pumpAndSettle();
      expect(core.children('bravo'), ['zulu', 'echo']);
      core.failMove = true;
      await drop(tester, 'alpha', 'bravo');
      expect(
        find.textContaining('Group order could not be saved'),
        findsWidgets,
      );
      expect(core.children('root'), ['alpha', 'bravo', 'charlie']);
    },
  );
  groupTest('Leaf and All entries menus omit recursive sort actions', (
    tester,
  ) async {
    await mount(tester);
    for (final target in [find.text('All entries'), key('group-alpha')]) {
      await tester.tap(target);
      await tester.pump();
      await tester.tap(find.byTooltip('Group menu'));
      await tester.pumpAndSettle();
      expect(find.text('Sort A–Z'), findsNothing);
      expect(find.text('Sort Z–A'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }
    await tester.tapAt(
      tester.getCenter(key('group-alpha')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('Sort A–Z'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  });
}
