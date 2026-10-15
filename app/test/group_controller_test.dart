import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/vault_controller.dart';
import 'widget_test.dart' show FakeCore, fixture;

class GroupCore extends FakeCore {
  Completer<void>? pending;
  bool failSave = false;
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    final result = await super.call(op, args);
    if (op == 'move_group') await pending?.future;
    if (op == 'save' && failSave) {
      throw const CoreException('File changed outside RW Pass', 'conflict');
    }
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late GroupCore core;
  late VaultController controller;
  setUp(() async {
    core = GroupCore()
      ..data = {
        ...fixture(),
        'groups': [
          {'id': 'root', 'name': 'Vault'},
          {'id': 'a', 'name': 'Zulu', 'parent_id': 'root'},
          {'id': 'child', 'name': 'Nested', 'parent_id': 'a'},
          {'id': 'leaf', 'name': 'Leaf', 'parent_id': 'child'},
          {'id': 'b', 'name': 'Alpha', 'parent_id': 'root'},
          {'id': 'c', 'name': 'Middle', 'parent_id': 'root'},
        ],
      };
    controller = VaultController(core: core);
    await controller.accept(core.data);
  });
  tearDown(() => controller.dispose());

  test('Snapshot keeps stored order instead of alphabetizing groups', () {
    expect(controller.vault!.groups.map((g) => g.id), [
      'root',
      'a',
      'child',
      'leaf',
      'b',
      'c',
    ]);
  });

  test(
    'Insertion slots reject no-ops, root moves, cycles and bad targets',
    () async {
      for (final target in ['a', 'child', 'leaf', 'missing']) {
        expect(controller.canMoveGroup('a', target), isFalse);
      }
      expect(controller.canMoveGroup('root', 'b'), isFalse);
      expect(controller.canMoveGroup('missing', 'b'), isFalse);
      for (final index in [-2, 0, 1, 4]) {
        expect(controller.canMoveGroup('a', 'root', index: index), isFalse);
      }
      expect(controller.canMoveGroup('a', 'root', index: 2), isTrue);
      expect(controller.canMoveGroup('a', 'root'), isTrue);
      expect(controller.canMoveGroup('c', 'root'), isFalse);
      expect(controller.canMoveGroup('c', 'root', index: 0), isTrue);
      expect(controller.canMoveGroup('a', 'b'), isTrue);
      expect(await controller.moveGroup('a', 'leaf'), isFalse);
      expect(core.requests, isEmpty);
    },
  );

  test(
    'Move forwards pre-removal index and saves, preserving selection',
    () async {
      controller.selectGroup('a');
      expect(await controller.moveGroup('a', 'root', index: 3), isTrue);
      expect(core.requests, ['move_group', 'save']);
      expect(core.arguments.first, {
        'id': 'a',
        'parent_id': 'root',
        'index': 3,
      });
      expect(controller.groupId, 'a');
      expect(controller.busy, isFalse);
    },
  );

  test('Sort saves selected subtree, leaves leaf groups alone', () async {
    expect(await controller.sortGroups('root', descending: true), isTrue);
    expect(core.requests, ['sort_groups', 'save']);
    expect(core.arguments.first, {'id': 'root', 'descending': true});
    core.requests.clear();
    expect(await controller.sortGroups('leaf'), isFalse);
    expect(await controller.sortGroups('missing'), isFalse);
    expect(core.requests, isEmpty);
  });

  test(
    'Pending move blocks concurrent drag/sort and clears busy on completion',
    () async {
      core.pending = Completer<void>();
      final move = controller.moveGroup('a', 'b');
      expect(controller.busy, isTrue);
      expect(await controller.moveGroup('b', 'c'), isFalse);
      expect(await controller.sortGroups('root'), isFalse);
      core.pending!.complete();
      expect(await move, isTrue);
      expect(core.requests, ['move_group', 'save']);
      expect(controller.busy, isFalse);
    },
  );

  test(
    'Save conflict is surfaced and does not leave a stuck busy indicator',
    () async {
      core.failSave = true;
      expect(await controller.moveGroup('a', 'b'), isFalse);
      expect(controller.error, contains('File changed outside RW Pass'));
      expect(controller.busy, isFalse);
    },
  );
}
