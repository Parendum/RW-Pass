import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/entry_count_badge.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:rw_pass/vault_icon.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show FakeCore, fixture;

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=';

Map<String, dynamic> _desktopFixture() => {
  ...fixture(),
  'custom_icons': {'saved-image': _png},
  'groups': [
    {'id': 'root', 'name': 'Personal vault', 'icon_id': 48},
    {
      'id': 'work',
      'parent_id': 'root',
      'name': 'Work',
      'custom_icon_uuid': 'saved-image',
    },
    {
      'id': 'engineering',
      'parent_id': 'work',
      'name': 'Engineering',
      'icon_id': 3,
    },
    {
      'id': 'production',
      'parent_id': 'engineering',
      'name': 'Production',
      'icon_id': 30,
    },
    {'id': 'personal', 'parent_id': 'root', 'name': 'Personal', 'icon_id': 60},
  ],
  'entries': [
    {...fixture()['entries'][0], 'custom_icon_uuid': 'saved-image'},
    {
      'id': 'engineering-entry',
      'group_id': 'engineering',
      'title': 'Cloud console',
      'username': 'cloud-user',
      'password': 'engineering-private-password',
      'url': 'https://cloud.example.test',
      'notes': 'Nested group note',
      'icon_id': 19,
    },
    {
      'id': 'production-entry',
      'group_id': 'production',
      'title': 'Build system',
      'username': 'release-user',
      'password': 'production-private-password',
      'url': 'https://build.example.test',
      'notes': 'Production notes',
      'icon_id': 30,
    },
    {
      'id': 'personal-entry',
      'group_id': 'personal',
      'title': 'Family account',
      'username': 'family-user',
      'password': 'family-private-password',
      'url': 'https://family.example.test',
      'notes': '',
      'icon_id': 9,
    },
    for (var i = 0; i < 12; i++)
      {
        'id': 'record-$i',
        'group_id': 'root',
        'title': 'Record ${i.toString().padLeft(2, '0')}',
        'username': 'person-$i@example.test',
        'password': 'record-private-password-$i',
        'url': 'https://records.example.test/${'long-path/' * 30}',
        'notes': 'A very long note ${'text ' * 100}',
        'icon_id': 0,
      },
  ],
};

Finder _key(String name) => find.byKey(ValueKey(name));

void _desktopTest(
  String description,
  Future<void> Function(WidgetTester) body,
) => testWidgets(
  description,
  body,
  variant: const TargetPlatformVariant({TargetPlatform.linux}),
);

class _SlowSyncCore extends FakeCore {
  final transfer = Completer<dynamic>();
  @override
  Future<dynamic> call(String op, [Map<String, dynamic> args = const {}]) {
    if (op == 'sync') return transfer.future;
    return super.call(op, args);
  }
}

Future<VaultController> _mount(
  WidgetTester tester, {
  Size size = const Size(1200, 800),
  FakeCore? engine,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final core = (engine ?? FakeCore())..data = _desktopFixture();
  final controller = VaultController(core: core);
  await tester.pumpWidget(RWPassApp(controller: controller));
  await tester.pumpAndSettle();
  await controller.accept(core.data);
  await tester.pumpAndSettle();
  addTearDown(() async {
    // Removing RWPassApp disposes the controller, including its idle timer.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  return controller;
}

Future<void> _expandTo(WidgetTester tester, String parent, String child) async {
  if (_key('group-$child').evaluate().isEmpty) {
    await tester.tap(_key('group-toggle-$parent'));
    await tester.pumpAndSettle();
  }
  expect(_key('group-$child'), findsOneWidget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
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

  _desktopTest(
    'Search and selection work during SFTP and filter the download',
    (tester) async {
      final core = _SlowSyncCore();
      final c = await _mount(tester, engine: core);
      c.configureSftp({
        'host': 'sftp.invalid',
        'username': 'test',
        'remote_path': '/vault.kdbx',
        'host_key_sha256': 'SHA256:test',
      }, cachePath: c.vault!.path);
      final sync = c.synchronize();
      await tester.pump();
      expect(c.busy, isTrue);
      final field = find.widgetWithText(TextField, 'Search entries');
      await tester.enterText(field, 'Cloud');
      await tester.pump();
      expect(_key('entry-one'), findsNothing);
      await tester.tap(_key('entry-engineering-entry'));
      await tester.pump();
      expect(c.selectedId, 'engineering-entry');
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.key_outlined),
            )
            .onPressed,
        isNotNull,
      );
      final edits = tester.widgetList<IconButton>(
        find.widgetWithIcon(IconButton, Icons.edit_outlined),
      );
      expect(edits, isNotEmpty);
      expect(edits.every((button) => button.onPressed == null), isTrue);
      final remote = _desktopFixture();
      remote['entries'].add({
        ...fixture()['entries'][0],
        'id': 'new',
        'title': 'Cloud backup',
      });
      core.transfer.complete({'state': 'downloaded', 'vault': remote});
      expect(await sync, isTrue);
      await tester.pumpAndSettle();
      expect(_key('entry-new'), findsOneWidget);
      expect(_key('entry-engineering-entry'), findsOneWidget);
      expect(_key('entry-one'), findsNothing);
      expect(tester.widget<TextField>(field).controller!.text, 'Cloud');
    },
  );

  _desktopTest('Unlock restores the visible filter only for the same vault', (
    tester,
  ) async {
    final core = FakeCore();
    final c = await _mount(tester, engine: core);
    final path = c.vault!.path;
    final field = find.widgetWithText(TextField, 'Search entries');
    await tester.enterText(field, 'Cloud');
    await tester.pumpAndSettle();
    await c.lock();
    await tester.pumpAndSettle();
    expect(find.text('Cloud'), findsNothing);
    expect(await c.unlock(path, 'test'), isTrue);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, 'Cloud');
    expect(_key('entry-engineering-entry'), findsOneWidget);
    expect(_key('entry-one'), findsNothing);
    await c.lock();
    core.data['path'] = '/tmp/other.kdbx';
    expect(await c.unlock('/tmp/other.kdbx', 'test'), isTrue);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(_key('entry-one'), findsOneWidget);
  });

  for (final size in [const Size(650, 460), const Size(1200, 800)]) {
    _desktopTest('Desktop panes fit $size without overflow', (tester) async {
      final controller = await _mount(tester, size: size);
      expect(_key('desktop-tree'), findsOneWidget);
      expect(_key('desktop-entry-table'), findsOneWidget);
      expect(_key('desktop-properties'), findsOneWidget);
      final tree = tester.getRect(_key('desktop-tree'));
      final table = tester.getRect(_key('desktop-entry-table'));
      final properties = tester.getRect(_key('desktop-properties'));
      expect(tree.width, greaterThanOrEqualTo(140));
      expect(tree.right, lessThanOrEqualTo(table.left));
      expect(table.left - tree.right, lessThanOrEqualTo(12));
      expect(properties.left, closeTo(table.left, 1));
      expect(properties.right, closeTo(table.right, 1));
      expect(table.bottom, lessThanOrEqualTo(properties.top));
      expect(properties.bottom, lessThanOrEqualTo(size.height));
      expect(table.height, greaterThan(80));
      expect(properties.height, greaterThanOrEqualTo(100));
      expect(tester.takeException(), isNull);
      await tester.tap(_key('entry-one'));
      await tester.pumpAndSettle();
      expect(controller.selectedId, 'one');
      expect(find.text('private-password'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final percent in [100, 125]) {
    for (final width in [650.0, 1200.0]) {
      _desktopTest(
        'SFTP toolbar keeps lock visible beside search at $width and $percent%',
        (tester) async {
          SharedPreferences.setMockInitialValues({
            'desktopUiScalePercent': percent,
          });
          final scale = percent / 100;
          final c = await _mount(
            tester,
            size: Size(width * scale, 800 * scale),
          );
          c.configureSftp({
            'host': 'sftp.invalid',
            'username': 'test',
            'remote_path': '/vault.kdbx',
          }, cachePath: c.vault!.path);
          c.search('');
          await tester.pumpAndSettle();
          final lock = find.byTooltip('Lock vault');
          final search = find.widgetWithText(TextField, 'Search entries');
          expect(
            find.ancestor(
              of: lock,
              matching: find.byType(SingleChildScrollView),
            ),
            findsNothing,
          );
          for (final label in ['Synchronize vault', 'Lock vault']) {
            final action = find.byTooltip(label);
            expect(
              action.hitTestable(at: const Alignment(-.8, 0)),
              findsOneWidget,
            );
            expect(
              action.hitTestable(at: const Alignment(.8, 0)),
              findsOneWidget,
            );
          }
          expect(
            tester.getRect(lock).right,
            lessThan(tester.getRect(search).left),
          );
          expect(tester.takeException(), isNull);
          await tester.tap(lock);
          await tester.pumpAndSettle();
          expect(c.vault, isNull);
        },
      );
    }
  }

  for (final percent in [100, 125]) {
    _desktopTest('Pane drags persist logical sizes at $percent% zoom', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'desktopTreeWidth': 246.0,
        'desktopPropertiesHeight': 180.0,
        'desktopUiScalePercent': percent,
      });
      final controller = await _mount(tester);
      final scale = percent / 100;
      final treeBefore = tester.getRect(_key('desktop-tree'));
      final propertiesBefore = tester.getRect(_key('desktop-properties'));
      expect(treeBefore.width, closeTo(246 * scale, 1));
      expect(propertiesBefore.height, closeTo(180 * scale, 1));
      final treeDrag = await tester.startGesture(
        tester.getCenter(_key('tree-divider')),
      );
      // First cross the gesture threshold, then measure an accepted drag. This
      // distinguishes coordinate errors from Flutter's intentional touch slop.
      await treeDrag.moveBy(const Offset(25, 0));
      await tester.pump();
      final treeDragBefore = tester.getRect(_key('desktop-tree'));
      await treeDrag.moveBy(const Offset(60, 0));
      await tester.pump();
      await treeDrag.up();
      await tester.pumpAndSettle();
      final treeAfter = tester.getRect(_key('desktop-tree'));
      expect(treeAfter.width, closeTo(treeDragBefore.width + 60, 2));
      expect(controller.desktopTreeWidth, closeTo(treeAfter.width / scale, 2));
      expect(
        controller.preferences!.getDouble('desktopTreeWidth'),
        closeTo(controller.desktopTreeWidth, .01),
      );
      final propertiesDrag = await tester.startGesture(
        tester.getCenter(_key('properties-divider')),
      );
      await propertiesDrag.moveBy(const Offset(0, -25));
      await tester.pump();
      final propertiesDragBefore = tester.getRect(_key('desktop-properties'));
      await propertiesDrag.moveBy(const Offset(0, -45));
      await tester.pump();
      await propertiesDrag.up();
      await tester.pumpAndSettle();
      final propertiesAfter = tester.getRect(_key('desktop-properties'));
      expect(
        propertiesAfter.height,
        closeTo(propertiesDragBefore.height + 45, 2),
      );
      expect(
        controller.desktopPropertiesHeight,
        closeTo(propertiesAfter.height / scale, 2),
      );
      expect(
        controller.preferences!.getDouble('desktopPropertiesHeight'),
        closeTo(controller.desktopPropertiesHeight, .01),
      );
      final restored = VaultController(core: FakeCore());
      await restored.initialize();
      expect(restored.desktopTreeWidth, controller.desktopTreeWidth);
      expect(
        restored.desktopPropertiesHeight,
        controller.desktopPropertiesHeight,
      );
      restored.dispose();
      expect(tester.takeException(), isNull);
    });
  }

  _desktopTest(
    'Tree badges align and count direct entries independently of search',
    (tester) async {
      final c = await _mount(tester);
      final badges = find.byType(EntryCountBadge);
      expect(tester.widgetList<EntryCountBadge>(badges).map((b) => b.count), [
        16,
        12,
        1,
        1,
        1,
        1,
      ]);
      final edge = tester.getRect(_key('desktop-tree')).right;
      for (var i = 0; i < 6; i++) {
        expect(tester.getRect(badges.at(i)).right, closeTo(edge - 12, 1));
      }
      await tester.enterText(find.byType(TextField).first, 'Cloud');
      await tester.pumpAndSettle();
      expect(c.filteredEntries, hasLength(1));
      expect(tester.widget<EntryCountBadge>(badges.first).count, 16);
      await tester.tap(badges.at(1));
      await tester.pumpAndSettle();
      expect(c.groupId, 'root');
      expect(c.filteredEntries, hasLength(12));
      expect(tester.widget<EntryCountBadge>(badges.at(1)).selected, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  _desktopTest('Recursive group disclosure and selection filter entries', (
    tester,
  ) async {
    final controller = await _mount(tester);
    await _expandTo(tester, 'root', 'work');
    await _expandTo(tester, 'work', 'engineering');
    await _expandTo(tester, 'engineering', 'production');
    await tester.tap(_key('group-toggle-work'));
    await tester.pumpAndSettle();
    expect(_key('group-engineering'), findsNothing);
    expect(_key('group-production'), findsNothing);
    await tester.tap(_key('group-toggle-work'));
    await tester.pumpAndSettle();
    expect(_key('group-engineering'), findsOneWidget);
    expect(_key('group-production'), findsOneWidget);
    await tester.tap(_key('group-production'));
    await tester.pumpAndSettle();
    expect(controller.groupId, 'production');
    expect(_key('entry-production-entry'), findsOneWidget);
    expect(_key('entry-one'), findsNothing);
    expect(_key('entry-engineering-entry'), findsNothing);
    expect(_key('entry-personal-entry'), findsNothing);
    // The existing search contract searches all groups, then restores the
    // selected group's filter when cleared.
    await tester.enterText(find.byType(TextField).first, 'Email');
    await tester.pumpAndSettle();
    expect(controller.query, 'Email');
    expect(_key('entry-one'), findsOneWidget);
    expect(_key('entry-production-entry'), findsNothing);
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pumpAndSettle();
    expect(_key('entry-production-entry'), findsOneWidget);
    expect(_key('entry-one'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  _desktopTest('Dense entry rows use saved artwork and built-in icons', (
    tester,
  ) async {
    await _mount(tester);
    final customRow = _key('entry-one');
    final builtinRow = _key('entry-engineering-entry');
    expect(tester.getSize(customRow).height, lessThanOrEqualTo(36));
    expect(tester.getSize(builtinRow).height, lessThanOrEqualTo(36));
    final customIcon = tester.widget<VaultIcon>(
      find.descendant(of: customRow, matching: find.byType(VaultIcon)),
    );
    expect(customIcon.customIcon, base64Decode(_png));
    expect(
      find.descendant(of: customRow, matching: find.byType(Image)),
      findsOneWidget,
    );
    final builtinIcon = tester.widget<VaultIcon>(
      find.descendant(of: builtinRow, matching: find.byType(VaultIcon)),
    );
    expect(builtinIcon.iconId, 19);
    expect(builtinIcon.customIcon, isNull);
    expect(
      find.descendant(
        of: builtinRow,
        matching: find.byIcon(Icons.email_outlined),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: customRow, matching: find.byType(CircleAvatar)),
      findsNothing,
    );
    final visibleRows = find.byWidgetPredicate(
      (widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith('entry-'),
    );
    expect(visibleRows.evaluate().length, greaterThanOrEqualTo(10));
    expect(tester.takeException(), isNull);
  });

  _desktopTest('Password reveal resets when selecting another entry', (
    tester,
  ) async {
    final controller = await _mount(tester);
    await tester.tap(_key('entry-one'));
    await tester.pumpAndSettle();
    expect(controller.selectedId, 'one');
    expect(find.text('private-password'), findsNothing);
    await tester.tap(find.byTooltip('Show password'));
    await tester.pumpAndSettle();
    expect(find.text('private-password'), findsOneWidget);
    await tester.tap(_key('entry-engineering-entry'));
    await tester.pumpAndSettle();
    expect(controller.selectedId, 'engineering-entry');
    expect(find.text('private-password'), findsNothing);
    expect(find.text('engineering-private-password'), findsNothing);
    expect(find.byTooltip('Show password'), findsOneWidget);
    await tester.tap(_key('entry-one'));
    await tester.pumpAndSettle();
    expect(find.text('private-password'), findsNothing);
    expect(find.byTooltip('Show password'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  _desktopTest(
    'Group Rename routes to its dialog without deleting or mutating',
    (tester) async {
      final controller = await _mount(tester);
      final core = controller.core as FakeCore;
      await _expandTo(tester, 'root', 'work');
      await tester.tap(_key('group-work'));
      await tester.pumpAndSettle();
      expect(controller.groupId, 'work');
      final before = [...core.requests];
      await tester.tap(find.byTooltip('Group menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename group…'));
      await tester.pumpAndSettle();
      expect(find.text('Rename group'), findsOneWidget);
      expect(find.text('Delete “Work”?'), findsNothing);
      expect(
        tester
            .widget<TextField>(find.widgetWithText(TextField, 'Group name'))
            .controller!
            .text,
        'Work',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(core.requests, before);
      expect(tester.takeException(), isNull);
    },
  );
}
