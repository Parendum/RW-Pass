import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/entry_columns.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'entry_columns_test.dart' show key, header, cell, headerMenu, columnTest;
import 'otp_integration_test.dart' show OtpCore;
import 'widget_test.dart' show fixture;

class MetadataCore extends OtpCore {
  final strengths = <Map<String, dynamic>>[];
  Completer<dynamic>? pendingStrength;
  bool unsupported = false;

  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    final result = await super.call(op, args);
    if (op != 'entry_strength') return result;
    strengths.add(Map<String, dynamic>.from(args));
    if (pendingStrength != null) return pendingStrength!.future;
    if (unsupported) throw const CoreException('Unavailable', 'unsupported');
    return {'empty': false, 'entropy_bits': 93.5, 'quality': 'Excellent'};
  }
}

Future<(MetadataCore, VaultController)> mountMetadata(
  WidgetTester tester, {
  int zoom = 100,
  bool pending = false,
  bool unsupported = false,
}) async {
  SharedPreferences.setMockInitialValues({'desktopUiScalePercent': zoom});
  tester.view.physicalSize = const Size(1600, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final core = MetadataCore()
    ..unsupported = unsupported
    ..pendingStrength = pending ? Completer<dynamic>() : null;
  final base = Map<String, dynamic>.from(fixture()['entries'][0]);
  core.data = {
    ...fixture(),
    'entries': [
      {
        ...base,
        'id': 'one',
        'title': 'Alpha',
        'created_at': '2024-12-01T10:11:00Z',
        'modified_at': '2024-01-02T10:11:00Z',
        'expires': false,
        'size_bytes': 900,
        'attachment_names': ['report.pdf', 'key.pub'],
        'attachment_count': 2,
        'background_color': '#12aBcD',
      },
      {
        ...base,
        'id': 'two',
        'title': 'Beta',
        'created_at': '2024-02-01T10:11:00Z',
        'modified_at': '2023-12-31T23:30:00-02:00',
        'expires': true,
        'expires_at': '2030-05-06T12:34:00Z',
        'size_bytes': 1024,
        'attachment_names': [],
        'background_color': 'invalid-color',
      },
      {
        ...base,
        'id': 'three',
        'title': 'Gamma',
        'password': '',
        'created_at': '2024-01-02T10:11:00Z',
        'modified_at': 'not-a-date',
        'expires': true,
        'size_bytes': 20 * 1024,
        'attachment_names': [],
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

Future<void> columns(
  WidgetTester tester,
  VaultController c,
  Set<EntryColumn> visible,
) async {
  await c.setEntryColumnLayout(c.entryColumnLayout.copyWith(visible: visible));
  await tester.pumpAndSettle();
}

List<String> order(WidgetTester tester) => ['one', 'two', 'three']
  ..sort(
    (a, b) => tester
        .getTopLeft(key('entry-$a'))
        .dy
        .compareTo(tester.getTopLeft(key('entry-$b')).dy),
  );

String textIn(WidgetTester tester, Finder target) => tester
    .widgetList<Text>(find.descendant(of: target, matching: find.byType(Text)))
    .map((text) => text.data ?? '')
    .join(' ');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, (call) async {
          if (call.method == 'hasUnlockSecret') return false;
          if (call.method.endsWith('Status')) return {'available': false};
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  columnTest(
    'Default attachment marker reflects actual attachments without loading strength',
    (tester) async {
      final (core, _) = await mountMetadata(tester);
      expect(
        tester.getRect(header(EntryColumn.hasAttachments)).left,
        lessThan(tester.getRect(header(EntryColumn.otp)).left),
      );
      expect(header(EntryColumn.modified), findsOneWidget);
      expect(key('entry-attachments-one'), findsOneWidget);
      expect(key('entry-attachments-two'), findsNothing);
      expect(key('entry-attachments-three'), findsNothing);
      expect(
        tester.widget<Icon>(key('entry-attachments-one')).icon,
        Icons.attach_file,
      );
      expect(find.byTooltip('2 attachments'), findsOneWidget);
      expect(core.strengths, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  columnTest(
    'Metadata displays local dates, Never, unknown values, filenames, and validated color',
    (tester) async {
      final (_, c) = await mountMetadata(tester);
      await columns(tester, c, {
        EntryColumn.title,
        EntryColumn.created,
        EntryColumn.modified,
        EntryColumn.expires,
        EntryColumn.attachments,
        EntryColumn.backgroundColor,
      });
      final date = DateTime.parse('2024-12-01T10:11:00Z').toLocal();
      final formats = MaterialLocalizations.of(
        tester.element(cell('one', EntryColumn.created)),
      );
      final expected =
          '${formats.formatCompactDate(date)} ${formats.formatTimeOfDay(TimeOfDay.fromDateTime(date), alwaysUse24HourFormat: true)}';
      expect(textIn(tester, cell('one', EntryColumn.created)), expected);
      expect(textIn(tester, cell('one', EntryColumn.expires)), 'Never');
      expect(textIn(tester, cell('three', EntryColumn.modified)), '—');
      expect(textIn(tester, cell('three', EntryColumn.expires)), '—');
      expect(
        textIn(tester, cell('one', EntryColumn.attachments)),
        'report.pdf, key.pub',
      );
      expect(key('entry-color-one'), findsOneWidget);
      expect(key('entry-color-two'), findsNothing);
      expect(key('entry-color-three'), findsNothing);
      final box =
          tester.widget<Container>(key('entry-color-one')).decoration!
              as BoxDecoration;
      expect(box.color, const Color(0xff12abcd));
      expect(tester.takeException(), isNull);
    },
  );

  columnTest(
    'Date headers sort UTC instants chronologically and put unknown dates last',
    (tester) async {
      final (_, c) = await mountMetadata(tester);
      await columns(tester, c, {
        EntryColumn.title,
        EntryColumn.created,
        EntryColumn.modified,
      });
      await tester.tap(header(EntryColumn.created));
      await tester.pumpAndSettle();
      expect(order(tester), ['three', 'two', 'one']);
      await tester.tap(header(EntryColumn.created));
      await tester.pumpAndSettle();
      expect(order(tester), ['one', 'two', 'three']);
      await tester.tap(header(EntryColumn.modified));
      await tester.pumpAndSettle();
      expect(order(tester), ['two', 'one', 'three']);
    },
  );

  columnTest('Size header sorts byte counts rather than formatted units', (
    tester,
  ) async {
    final (_, c) = await mountMetadata(tester);
    await columns(tester, c, {EntryColumn.title, EntryColumn.size});
    expect(textIn(tester, cell('one', EntryColumn.size)), '900 B');
    expect(textIn(tester, cell('two', EntryColumn.size)), '1.00 KiB');
    expect(textIn(tester, cell('three', EntryColumn.size)), '20.00 KiB');
    await tester.tap(header(EntryColumn.size));
    await tester.pumpAndSettle();
    expect(order(tester), ['one', 'two', 'three']);
    await tester.tap(header(EntryColumn.size));
    await tester.pumpAndSettle();
    expect(order(tester), ['three', 'two', 'one']);
  });

  columnTest(
    'Strength menu opt-in sends IDs only, caches results, and leaves empty passwords blank',
    (tester) async {
      final (core, c) = await mountMetadata(tester);
      await headerMenu(tester);
      await tester.ensureVisible(key('column-menu-passwordStrength'));
      await tester.tap(key('column-menu-passwordStrength'));
      await tester.pumpAndSettle();
      expect(core.strengths, [
        {'id': 'one'},
        {'id': 'two'},
      ]);
      expect(jsonEncode(core.strengths), isNot(contains('private-password')));
      expect(key('entry-strength-one'), findsOneWidget);
      expect(key('entry-strength-three'), findsNothing);
      expect(find.byTooltip('Excellent · 93.50 bit'), findsNWidgets(2));
      await tester.tap(header(EntryColumn.title));
      await tester.pumpAndSettle();
      c.select('two');
      await tester.pumpAndSettle();
      expect(core.strengths, hasLength(2));
      core.data = {
        ...core.data,
        'entries': [
          for (final entry in core.data['entries'])
            {
              ...entry,
              if (entry['id'] == 'one') 'password': 'edited-test-password',
            },
        ],
      };
      await c.accept(core.data);
      await tester.pumpAndSettle();
      expect(core.strengths.where((args) => args['id'] == 'one'), hasLength(2));
      expect(
        jsonEncode(core.strengths),
        isNot(contains('edited-test-password')),
      );
      expect(tester.takeException(), isNull);
    },
  );

  columnTest(
    'Unsupported strength stays unknown rather than appearing strong',
    (tester) async {
      final (_, c) = await mountMetadata(tester, unsupported: true);
      await columns(tester, c, {
        EntryColumn.title,
        EntryColumn.passwordStrength,
      });
      expect(find.byTooltip('Password strength unavailable'), findsNWidgets(2));
      expect(
        tester.widget<Icon>(key('entry-strength-one')).icon,
        Icons.help_outline,
      );
      expect(key('entry-strength-three'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  columnTest(
    'Hiding strength and locking discard pending results without scanning remaining entries',
    (tester) async {
      final (core, c) = await mountMetadata(tester, pending: true);
      await columns(tester, c, {
        EntryColumn.title,
        EntryColumn.passwordStrength,
      });
      expect(core.strengths, [
        {'id': 'one'},
      ]);
      final first = core.pendingStrength!;
      await columns(tester, c, {EntryColumn.title});
      first.complete({'empty': false, 'entropy_bits': 999, 'quality': 'STALE'});
      await tester.pumpAndSettle();
      expect(core.strengths, hasLength(1));
      expect(find.byTooltip('STALE · 999.00 bit'), findsNothing);
      core.pendingStrength = Completer<dynamic>();
      await columns(tester, c, {
        EntryColumn.title,
        EntryColumn.passwordStrength,
      });
      expect(core.strengths, hasLength(2));
      await c.lock();
      await tester.pumpAndSettle();
      core.pendingStrength!.complete({
        'empty': false,
        'entropy_bits': 999,
        'quality': 'STALE',
      });
      await tester.pumpAndSettle();
      expect(key('entry-strength-one'), findsNothing);
      expect(core.strengths, hasLength(2));
      core.pendingStrength = null;
      await c.accept(core.data);
      await tester.pumpAndSettle();
      expect(core.strengths, hasLength(4));
      expect(find.byTooltip('Excellent · 93.50 bit'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );

  for (final zoom in [100, 125]) {
    columnTest(
      'Fit to contents bounds display widths and never measures raw passwords at $zoom%',
      (tester) async {
        final (core, c) = await mountMetadata(tester, zoom: zoom);
        core.data = {
          ...core.data,
          'entries': [
            for (final entry in core.data['entries'])
              {
                ...entry,
                'title': 'Long title ${'x' * 400}',
                'password': 'secret-${'X' * 1000}',
              },
          ],
        };
        await c.accept(core.data);
        await columns(tester, c, {
          EntryColumn.hasAttachments,
          EntryColumn.otp,
          EntryColumn.title,
          EntryColumn.password,
          EntryColumn.size,
          EntryColumn.backgroundColor,
        });
        await headerMenu(tester);
        await tester.ensureVisible(find.text('Fit to contents'));
        await tester.tap(find.text('Fit to contents'));
        await tester.pumpAndSettle();
        expect(c.entryColumnLayout.widths[EntryColumn.title], 600);
        expect(
          c.entryColumnLayout.widths[EntryColumn.password],
          inInclusiveRange(80, 200),
        );
        for (final column in c.entryColumnLayout.visible) {
          expect(
            c.entryColumnLayout.widths[column],
            column.iconOnly ? 40 : inInclusiveRange(80, 600),
          );
        }
        expect(
          tester.getRect(header(EntryColumn.title)).width,
          closeTo(600 * zoom / 100, 1),
        );
        expect(find.text('secret-${'X' * 1000}'), findsNothing);
        expect(core.strengths, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
