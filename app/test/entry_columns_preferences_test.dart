import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/entry_columns.dart';
import 'package:rw_pass/entry_column_chooser.dart';
import 'package:rw_pass/models.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoCore implements VaultCore {
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    throw StateError('Column preferences must not call the vault core.');
  }

  @override
  void dispose() {}
}

class _NoNative extends PlatformService {
  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? arguments]) async {
    return (method.endsWith('Status') ? {'available': false} : false) as T?;
  }
}

class _DelayedPreferences implements SharedPreferences {
  final writes = <String>[];
  final gates = <Completer<bool>>[];
  String? stored;

  @override
  Future<bool> setString(String key, String value) async {
    expect(key, 'desktopEntryColumns');
    writes.add(value);
    final gate = Completer<bool>();
    gates.add(gate);
    final result = await gate.future;
    stored = value;
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

VaultController controller() =>
    VaultController(core: _NoCore(), platform: _NoNative());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('fresh defaults include MCP alongside the KeePassXC indicators', () {
    final layout = EntryColumnLayout.defaults();
    expect(layout.order, EntryColumn.values);
    expect(layout.visible, {
      EntryColumn.hasAttachments,
      EntryColumn.otp,
      EntryColumn.mcp,
      EntryColumn.title,
      EntryColumn.username,
      EntryColumn.url,
      EntryColumn.notes,
      EntryColumn.modified,
    });
    expect(layout.widths, isEmpty);
    expect(EntryColumn.values.map((column) => column.name), [
      'hasAttachments',
      'otp',
      'mcp',
      'title',
      'username',
      'password',
      'url',
      'notes',
      'expires',
      'created',
      'modified',
      'attachments',
      'size',
      'passwordStrength',
      'backgroundColor',
      'group',
      'groupPath',
    ]);
    expect(EntryColumn.values.map((column) => column.label), [
      'Has attachments',
      'Has TOTP',
      'MCP',
      'Title',
      'Username',
      'Password',
      'URL',
      'Notes',
      'Expires',
      'Created',
      'Modified',
      'Attachments',
      'Size',
      'Password strength',
      'Background color',
      'Group',
      'Group path',
    ]);
    expect(EntryColumn.values.map((column) => column.defaultWidth), [
      40,
      40,
      40,
      220,
      180,
      160,
      240,
      220,
      180,
      180,
      180,
      220,
      100,
      40,
      40,
      160,
      220,
    ]);
    expect(EntryColumn.values.where((column) => column.iconOnly), [
      EntryColumn.hasAttachments,
      EntryColumn.otp,
      EntryColumn.mcp,
      EntryColumn.passwordStrength,
      EntryColumn.backgroundColor,
    ]);
  });

  test(
    'old version1 layouts retain their order and hide all newly added columns',
    () {
      const oldIds = [
        'otp',
        'title',
        'username',
        'password',
        'url',
        'notes',
        'group',
        'groupPath',
      ];
      final layout = EntryColumnLayout.fromJson({
        'version': 1,
        'order': oldIds,
        'visible': ['otp', 'title', 'username', 'url', 'notes'],
        'widths': {'title': 310, 'otp': 40},
      });
      expect(layout.order.take(8).map((column) => column.name), oldIds);
      expect(layout.order.skip(8).map((column) => column.name), [
        'hasAttachments',
        'mcp',
        'expires',
        'created',
        'modified',
        'attachments',
        'size',
        'passwordStrength',
        'backgroundColor',
      ]);
      expect(layout.visible, {
        EntryColumn.otp,
        EntryColumn.title,
        EntryColumn.username,
        EntryColumn.url,
        EntryColumn.notes,
      });
      expect(layout.widths, {EntryColumn.title: 310, EntryColumn.otp: 40});
      expect(layout.toJson()['version'], 1);
      expect(
        EntryColumnLayout.fromJson(layout.toJson()).toJson(),
        layout.toJson(),
      );
    },
  );

  test(
    'MCP appears in an existing desktop layout but can be hidden permanently',
    () {
      final oldOrder = EntryColumn.values
          .where((c) => c != EntryColumn.mcp)
          .map((c) => c.name)
          .toList();
      final migrated = EntryColumnLayout.fromJson({
        'version': 1,
        'order': oldOrder,
        'visible': ['title', 'otp'],
        'widths': {'title': 300},
      });
      expect(migrated.visible, {
        EntryColumn.title,
        EntryColumn.otp,
        EntryColumn.mcp,
      });
      expect(migrated.order, EntryColumn.values);
      expect(migrated.widths[EntryColumn.title], 300);
      final hidden = migrated.copyWith(visible: {EntryColumn.title});
      expect(EntryColumnLayout.fromJson(hidden.toJson()).visible, {
        EntryColumn.title,
      });
    },
  );

  test(
    'every icon-only width remains fixed at40 without adding absent overrides',
    () {
      final iconColumns = EntryColumn.values
          .where((column) => column.iconOnly)
          .toList();
      final layout = EntryColumnLayout.defaults().copyWith(
        widths: {
          for (final column in iconColumns) column: 900,
          EntryColumn.size: 40,
        },
      );
      expect(layout.widths, {
        for (final column in iconColumns) column: 40,
        EntryColumn.size: 80,
      });
      final restored = EntryColumnLayout.fromJson(layout.toJson());
      expect(restored.widths, layout.widths);
      expect(restored.widths.containsKey(EntryColumn.title), isFalse);
    },
  );

  test('roundtrip retains hidden-column order and only explicit widths', () {
    final layout = EntryColumnLayout.defaults().copyWith(
      order: [EntryColumn.groupPath, EntryColumn.password, EntryColumn.title],
      visible: {EntryColumn.groupPath, EntryColumn.title},
      widths: {EntryColumn.title: 340, EntryColumn.groupPath: 450},
    );
    final restored = EntryColumnLayout.fromJson(
      jsonDecode(jsonEncode(layout.toJson())),
    );
    expect(restored.toJson(), layout.toJson());
    expect(restored.order.take(3), [
      EntryColumn.groupPath,
      EntryColumn.password,
      EntryColumn.title,
    ]);
    expect(restored.visible.contains(EntryColumn.password), isFalse);
    expect(restored.widths.keys, {EntryColumn.title, EntryColumn.groupPath});
    expect(restored.copyWith(widths: {}).widths, isEmpty);
  });

  test('layout copies input collections and exposes immutable views', () {
    final order = [EntryColumn.url];
    final visible = {EntryColumn.url};
    final widths = <EntryColumn, num>{EntryColumn.url: 360};
    final layout = EntryColumnLayout(
      order: order,
      visible: visible,
      widths: widths,
    );
    order.clear();
    visible.clear();
    widths.clear();
    expect(layout.order.first, EntryColumn.url);
    expect(layout.visible, {EntryColumn.url});
    expect(layout.widths, {EntryColumn.url: 360});
    expect(() => layout.order.clear(), throwsUnsupportedError);
    expect(() => layout.visible.clear(), throwsUnsupportedError);
    expect(() => layout.widths.clear(), throwsUnsupportedError);
  });

  test('malformed versions and field types fall back safely', () {
    for (final raw in [
      null,
      'invalid',
      1,
      [],
      {},
      {'version': 2},
      {'version': true},
    ]) {
      expect(
        EntryColumnLayout.fromJson(raw).toJson(),
        EntryColumnLayout.defaults().toJson(),
      );
    }
    final layout = EntryColumnLayout.fromJson({
      'version': 1,
      'order': 42,
      'visible': false,
      'widths': ['bad'],
    });
    expect(layout.toJson(), EntryColumnLayout.defaults().toJson());
  });

  test(
    'unknown and duplicate columns are filtered and missing IDs appended',
    () {
      final layout = EntryColumnLayout.fromJson({
        'version': 1,
        'order': ['url', 'unknown', 'url', null, 4, 'title'],
        'visible': ['url', 'url', 'unknown', false],
        'widths': {
          'title': -3,
          'url': 9000,
          'otp': 700,
          'username': double.infinity,
          'password': '200',
          'group': double.nan,
          'unknown': 300,
        },
      });
      expect(layout.order, [
        EntryColumn.url,
        EntryColumn.title,
        ...EntryColumn.values.where(
          (column) => column != EntryColumn.url && column != EntryColumn.title,
        ),
      ]);
      expect(layout.visible, {EntryColumn.url});
      expect(layout.widths, {
        EntryColumn.title: 80,
        EntryColumn.url: 1200,
        EntryColumn.otp: 40,
      });
      expect(jsonEncode(layout.toJson()), isNot(contains('unknown')));
    },
  );

  test('an empty visible selection always leaves Title available', () {
    expect(EntryColumnLayout.defaults().copyWith(visible: {}).visible, {
      EntryColumn.title,
    });
    expect(
      EntryColumnLayout.fromJson({
        'version': 1,
        'visible': ['future-column'],
      }).visible,
      {EntryColumn.title},
    );
    expect(EntryColumnLayout.fromJson({'version': 1, 'visible': []}).visible, {
      EntryColumn.title,
    });
  });

  test(
    'controller initializes invalid preference types without failing',
    () async {
      for (final value in [
        false,
        8,
        ['title'],
        '{broken',
        'null',
        '[]',
        '{"version":99}',
      ]) {
        SharedPreferences.setMockInitialValues({'desktopEntryColumns': value});
        final c = controller();
        await c.initialize();
        expect(
          c.entryColumnLayout.toJson(),
          EntryColumnLayout.defaults().toJson(),
        );
        c.dispose();
      }
    },
  );

  test(
    'controller saves ordering, widths, visibility and reset across initialize',
    () async {
      final c = controller();
      await c.initialize();
      final changed = c.entryColumnLayout.copyWith(
        order: [EntryColumn.notes, EntryColumn.otp],
        visible: {EntryColumn.notes, EntryColumn.otp},
        widths: {EntryColumn.notes: 275},
      );
      var notifications = 0;
      c.addListener(() => notifications++);
      final saving = c.setEntryColumnLayout(changed);
      expect(c.entryColumnLayout, same(changed));
      expect(notifications, 1);
      await saving;
      final reopened = controller();
      await reopened.initialize();
      expect(reopened.entryColumnLayout.toJson(), changed.toJson());
      await reopened.setEntryColumnLayout(EntryColumnLayout.defaults());
      final reset = controller();
      await reset.initialize();
      expect(
        reset.entryColumnLayout.toJson(),
        EntryColumnLayout.defaults().toJson(),
      );
      c.dispose();
      reopened.dispose();
      reset.dispose();
    },
  );

  test(
    'preference writes serialize and a delayed old write cannot win',
    () async {
      final prefs = _DelayedPreferences();
      final c = controller()..preferences = prefs;
      final first = EntryColumnLayout.defaults().copyWith(
        visible: {EntryColumn.title},
      );
      final last = first.copyWith(
        order: [EntryColumn.url],
        visible: {EntryColumn.url},
        widths: {EntryColumn.url: 370},
      );
      final firstWrite = c.setEntryColumnLayout(first);
      final lastWrite = c.setEntryColumnLayout(last);
      expect(c.entryColumnLayout, same(last));
      await Future<void>.delayed(Duration.zero);
      expect(prefs.writes.length, 1);
      prefs.gates.first.complete(true);
      await firstWrite;
      await Future<void>.delayed(Duration.zero);
      expect(prefs.writes.length, 2);
      prefs.gates.last.complete(true);
      await lastWrite;
      expect(jsonDecode(prefs.stored!), last.toJson());
      c.dispose();
    },
  );

  test('reentrant listener updates retain their write order', () async {
    final c = controller();
    await c.initialize();
    final first = EntryColumnLayout.defaults().copyWith(
      visible: {EntryColumn.title},
    );
    final last = first.copyWith(visible: {EntryColumn.notes});
    Future<void>? nested;
    c.addListener(() {
      if (identical(c.entryColumnLayout, first)) {
        nested = c.setEntryColumnLayout(last);
      }
    });
    await c.setEntryColumnLayout(first);
    await nested;
    expect(
      jsonDecode(c.preferences!.getString('desktopEntryColumns')!),
      last.toJson(),
    );
    c.dispose();
  });

  test(
    'failed preference write does not block a later successful update',
    () async {
      final prefs = _DelayedPreferences();
      final c = controller()..preferences = prefs;
      final firstWrite = c.setEntryColumnLayout(EntryColumnLayout.defaults());
      final observedFailure = expectLater(firstWrite, throwsStateError);
      final last = EntryColumnLayout.defaults().copyWith(
        visible: {EntryColumn.url},
      );
      final lastWrite = c.setEntryColumnLayout(last);
      await Future<void>.delayed(Duration.zero);
      prefs.gates.first.completeError(StateError('storage unavailable'));
      await observedFailure;
      await Future<void>.delayed(Duration.zero);
      prefs.gates.last.complete(true);
      await lastWrite;
      expect(jsonDecode(prefs.stored!), last.toJson());
      c.dispose();
    },
  );

  test('entry metadata reads attachments, UTC times, size and color', () {
    final entry = VaultEntry({
      'attachment_names': ['invoice.pdf', 'image.png'],
      'attachment_count': 2,
      'created_at': '2026-10-14T10:11:12Z',
      'modified_at': '2026-10-14T12:11:12+02:00',
      'expires_at': '2027-01-01T00:00:00.250Z',
      'expires': true,
      'size_bytes': 12345,
      'background_color': '#aB01EF',
    });
    expect(entry.attachmentNames, ['invoice.pdf', 'image.png']);
    expect(entry.attachmentCount, 2);
    expect(entry.hasAttachments, isTrue);
    expect(entry.createdAt, DateTime.utc(2026, 10, 14, 10, 11, 12));
    expect(entry.modifiedAt, entry.createdAt);
    expect(entry.modifiedAt!.isUtc, isTrue);
    expect(entry.expiresAt, DateTime.utc(2027, 1, 1, 0, 0, 0, 250));
    expect(entry.expires, isTrue);
    expect(entry.sizeBytes, 12345);
    expect(entry.backgroundColor, '#aB01EF');
    expect(() => entry.attachmentNames.clear(), throwsUnsupportedError);
  });

  test('absent and malformed entry metadata remains safe', () {
    final missing = VaultEntry({});
    expect(missing.attachmentNames, isEmpty);
    expect(missing.attachmentCount, 0);
    expect(missing.hasAttachments, isFalse);
    expect(missing.createdAt, isNull);
    expect(missing.modifiedAt, isNull);
    expect(missing.expiresAt, isNull);
    expect(missing.expires, isFalse);
    expect(missing.sizeBytes, isNull);
    expect(missing.backgroundColor, isNull);
    final malformed = VaultEntry({
      'attachment_names': ['kept.txt', 3, null],
      'attachment_count': -1,
      'created_at': 'not a date',
      'modified_at': 42,
      'expires_at': '2026-10-14',
      'expires': 'true',
      'size_bytes': -1,
      'background_color': '#12345678',
    });
    expect(malformed.attachmentNames, ['kept.txt']);
    expect(malformed.attachmentCount, 1);
    expect(malformed.createdAt, isNull);
    expect(malformed.modifiedAt, isNull);
    expect(malformed.expiresAt, isNull);
    expect(malformed.expires, isFalse);
    expect(malformed.sizeBytes, isNull);
    expect(malformed.backgroundColor, isNull);
    expect(VaultEntry({'size_bytes': 0}).sizeBytes, 0);
    expect(VaultEntry({'background_color': '#12345'}).backgroundColor, isNull);
  });

  testWidgets('compact chooser scrolls through all 17 column options', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: EntryColumnChooser(layout: EntryColumnLayout.defaults()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final first = find.byKey(const ValueKey('column-option-hasAttachments'));
    expect(tester.getSize(first).height, 32);
    expect(
      tester.widget<Text>(find.text('Has attachments')).style!.fontSize,
      12,
    );
    final last = find.byKey(const ValueKey('column-check-groupPath'));
    await tester.scrollUntilVisible(
      last,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(last, findsOneWidget);
    await tester.tap(last);
    await tester.pump();
    expect(tester.widget<CheckboxListTile>(last).value, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'column preference contains presentation metadata and no vault values',
    () async {
      final c = controller();
      await c.initialize();
      c.vault = Vault({
        'name': 'PRIVATE_VAULT_NAME',
        'path': '/PRIVATE_PATH/vault.kdbx',
        'groups': [],
        'entries': [
          {
            'id': 'PRIVATE_ID',
            'title': 'PRIVATE_TITLE',
            'username': 'PRIVATE_USERNAME',
            'password': 'PRIVATE_PASSWORD',
            'url': 'https://private.example',
            'notes': 'PRIVATE_NOTES',
          },
        ],
      });
      c.currentKeyFile = '/PRIVATE_KEY_FILE';
      await c.setEntryColumnLayout(
        c.entryColumnLayout.copyWith(visible: EntryColumn.values),
      );
      final prefs = c.preferences!;
      expect(prefs.getKeys(), {'desktopEntryColumns'});
      final persisted = prefs.getString('desktopEntryColumns')!;
      expect(persisted, isNot(contains('PRIVATE')));
      expect(persisted, isNot(contains('private.example')));
      expect(
        jsonDecode(persisted).keys,
        unorderedEquals(['version', 'order', 'visible', 'widths']),
      );
      c.dispose();
    },
  );
}
