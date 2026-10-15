import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/vault_controller.dart';
import 'widget_test.dart' show FakeCore, fixture;

class EntryMoveCore extends FakeCore {
  Completer<void>? pending;
  bool failSave = false;
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    final response = await super.call(op, args);
    if (op == 'move_entries') {
      await pending?.future;
      data = {
        ...data,
        'entries': [
          for (final entry in data['entries'])
            {
              ...entry,
              if ((args['ids'] as List).contains(entry['id']))
                'group_id': args['group_id'],
            },
        ],
      };
      return data;
    }
    if (op == 'save' && failSave) {
      throw const CoreException('Save conflict', 'conflict');
    }
    return response;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late EntryMoveCore core;
  late VaultController c;
  setUp(() async {
    core = EntryMoveCore()
      ..data = {
        ...fixture(),
        'groups': [
          {'id': 'root', 'name': 'Vault'},
          {'id': 'work', 'name': 'Work', 'parent_id': 'root'},
          {'id': 'personal', 'name': 'Personal', 'parent_id': 'root'},
        ],
        'entries': [
          fixture()['entries'][0],
          {...fixture()['entries'][0], 'id': 'two', 'title': 'Second'},
          {...fixture()['entries'][0], 'id': 'three', 'group_id': 'personal'},
        ],
      };
    c = VaultController(core: core);
    await c.accept(core.data);
  });
  tearDown(() => c.dispose());

  test('Invalid and same-parent-only drops do not call the core', () async {
    expect(await c.moveEntries([], 'root'), isFalse);
    expect(await c.moveEntries(['one'], 'missing'), isFalse);
    expect(await c.moveEntries(['one', 'missing'], 'root'), isFalse);
    expect(await c.moveEntries(['one', 'two'], 'work'), isFalse);
    expect(core.requests, isEmpty);
    expect(c.canMoveEntries(['one', 'three'], 'personal'), isTrue);
  });

  test('Batch move sends only deduplicated IDs and saves once', () async {
    c.selectGroup('work');
    c.select('one');
    expect(await c.moveEntries(['one', 'two', 'one'], 'personal'), isTrue);
    expect(core.requests, ['move_entries', 'save']);
    expect(core.arguments.first, {
      'ids': ['one', 'two'],
      'group_id': 'personal',
    });
    expect(c.groupId, 'work');
    expect(c.selectedId, isNull);
    expect(c.filteredEntries, isEmpty);
    expect(
      c.vault!.entries.first.password,
      fixture()['entries'][0]['password'],
    );
  });

  test(
    'Global search stays active and keeps a moved matching entry selected',
    () async {
      c.selectGroup('work');
      c.search('Email');
      c.select('one');
      expect(await c.moveEntries(['one'], 'root'), isTrue);
      expect(c.query, 'Email');
      expect(c.groupId, 'work');
      expect(c.selectedId, 'one');
      expect(c.selected!.groupId, 'root');
    },
  );

  test(
    'Busy prevents overlapping moves, and completion restores controls',
    () async {
      core.pending = Completer<void>();
      final move = c.moveEntries(['one'], 'personal');
      expect(c.busy, isTrue);
      expect(await c.moveEntries(['two'], 'root'), isFalse);
      core.pending!.complete();
      expect(await move, isTrue);
      expect(core.requests, ['move_entries', 'save']);
      expect(c.busy, isFalse);
    },
  );

  test(
    'Save conflict reports error and clears hidden properties without changing view',
    () async {
      c.selectGroup('work');
      c.select('one');
      core.failSave = true;
      expect(await c.moveEntries(['one'], 'personal'), isFalse);
      expect(c.error, 'Save conflict');
      expect(c.busy, isFalse);
      expect(c.groupId, 'work');
      expect(c.selectedId, isNull);
      expect(c.vault!.entries.first.groupId, 'personal');
    },
  );
}
