import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/browser_connections.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_scale_test.dart' show NoNativePlatform;
import 'settings_navigation_test.dart' show chooseTab;
import 'widget_test.dart' show FakeCore, fixture;

class ConnectionsCore extends FakeCore {
  List<String> names = ['Firefox — Personal', 'Firefox — Work'];
  final calls = <(String, Map<String, dynamic>)>[];
  Completer<dynamic>? pendingLoad;
  bool failLoad = false;
  bool failSave = false;

  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    calls.add((op, Map<String, dynamic>.from(args)));
    if (op == 'browser_connections') {
      if (failLoad) throw const CoreException('Fixture read failed');
      final pending = pendingLoad;
      pendingLoad = null;
      return pending?.future ??
          {
            'connections': [
              for (final name in names)
                {'id': name, 'key': 'PRIVATE_PAIRING_KEY'},
            ],
          };
    }
    if (op == 'browser_connection_remove') {
      names.remove(args['id']);
      return data;
    }
    if (op == 'save' && failSave) {
      throw const CoreException('Fixture encrypted save failed');
    }
    return super.call(op, args);
  }
}

class ConnectionsController extends VaultController {
  ConnectionsController(ConnectionsCore core)
    : super(core: core, platform: NoNativePlatform());
  final saved = <(int?, String?)>[];

  @override
  void notifyLocalSave({int? session, String? path}) {
    saved.add((session, path));
  }
}

Future<ConnectionsController> controllerFixture(
  ConnectionsCore core, {
  bool registerCleanup = true,
}) async {
  final c = ConnectionsController(core);
  await c.initialize();
  await c.accept(core.data);
  if (registerCleanup) addTearDown(c.dispose);
  return c;
}

class PanelHost extends StatefulWidget {
  const PanelHost({super.key, required this.controller});
  final ConnectionsController controller;
  @override
  State<PanelHost> createState() => _PanelHostState();
}

class _PanelHostState extends State<PanelHost> {
  @override
  void dispose() {
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(body: BrowserConnections(controller: widget.controller)),
  );
}

Future<ConnectionsController> mountPanel(
  WidgetTester tester,
  ConnectionsCore core,
) async {
  final c = await controllerFixture(core, registerCleanup: false);
  await tester.pumpWidget(PanelHost(controller: c));
  await tester.pumpAndSettle();
  addTearDown(() async => tester.pumpWidget(const SizedBox.shrink()));
  return c;
}

Finder remove(String name) => find.byKey(ValueKey('remove-browser-$name'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('controller reads names only without saving', () async {
    final core = ConnectionsCore();
    final c = await controllerFixture(core);
    core.calls.clear();
    expect(
      await c.browserConnections(c.sessionRevision, c.vault!.path),
      core.names,
    );
    expect(core.calls.map((call) => call.$1), ['browser_connections']);
    expect(c.saved, isEmpty);
  });

  test(
    'removal invalidates browser requests, saves once and schedules sync',
    () async {
      final core = ConnectionsCore();
      final c = await controllerFixture(core);
      final session = c.sessionRevision;
      final path = c.vault!.path;
      final revision = c.browserRevision;
      core.calls.clear();
      expect(
        await c.removeBrowserConnection('Firefox — Work', session, path),
        isTrue,
      );
      expect(core.calls.map((call) => call.$1), [
        'browser_connection_remove',
        'save',
      ]);
      expect(core.calls.first.$2, {'id': 'Firefox — Work'});
      expect(c.browserRevision, revision + 1);
      expect(c.saved, [(session, path)]);
      expect(core.names, ['Firefox — Personal']);
    },
  );

  test(
    'late metadata and stale removal cannot cross a vault session',
    () async {
      final core = ConnectionsCore();
      final c = await controllerFixture(core);
      final session = c.sessionRevision;
      final path = c.vault!.path;
      final pending = Completer<dynamic>();
      core.pendingLoad = pending;
      final reading = c.browserConnections(session, path);
      final rejected = expectLater(reading, throwsA(isA<CoreException>()));
      await c.lock();
      pending.complete({
        'connections': [
          {'id': 'Old vault browser'},
        ],
      });
      await rejected;
      core.calls.clear();
      expect(
        await c.removeBrowserConnection('Firefox — Work', session, path),
        isFalse,
      );
      expect(core.calls, isEmpty);
    },
  );

  test(
    'listener-triggered lock rejects removal before the mutation starts',
    () async {
      final core = ConnectionsCore();
      final c = await controllerFixture(core);
      final session = c.sessionRevision;
      final path = c.vault!.path;
      Future<void>? locking;
      var shouldLock = true;
      void lockOnChange() {
        if (shouldLock) {
          shouldLock = false;
          locking = c.lock();
        }
      }

      c.addListener(lockOnChange);
      expect(
        await c.removeBrowserConnection('Firefox — Work', session, path),
        isFalse,
      );
      await locking;
      c.removeListener(lockOnChange);
      expect(
        core.calls.where((call) => call.$1 == 'browser_connection_remove'),
        isEmpty,
      );
      expect(core.names, contains('Firefox — Work'));
    },
  );

  testWidgets(
    'names are listed without keys and removal requires confirmation',
    (tester) async {
      final core = ConnectionsCore();
      final c = await mountPanel(tester, core);
      expect(find.text('Firefox — Work'), findsOneWidget);
      expect(find.textContaining('PRIVATE_PAIRING_KEY'), findsNothing);
      await tester.tap(remove('Firefox — Work'));
      await tester.pumpAndSettle();
      expect(find.textContaining('must pair again'), findsOneWidget);
      expect(find.textContaining('available to use again'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        core.calls.where((call) => call.$1 == 'browser_connection_remove'),
        isEmpty,
      );
      await tester.tap(remove('Firefox — Work'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-remove-browser')));
      await tester.pumpAndSettle();
      expect(find.text('Firefox — Work'), findsNothing);
      expect(find.text('Firefox — Personal'), findsOneWidget);
      expect(c.saved, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('load failure retries and pairing snapshot refreshes the list', (
    tester,
  ) async {
    final core = ConnectionsCore()..failLoad = true;
    final c = await mountPanel(tester, core);
    expect(
      find.text('Could not load connected browsers. Try again.'),
      findsOneWidget,
    );
    core.failLoad = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Firefox — Work'), findsOneWidget);
    core.names.add('Firefox — New profile');
    await c.accept(core.data); // Pairing uses this same snapshot refresh.
    await tester.pumpAndSettle();
    expect(find.text('Firefox — New profile'), findsOneWidget);
  });

  testWidgets('failed save is visible and is never acknowledged as persisted', (
    tester,
  ) async {
    final core = ConnectionsCore()..failSave = true;
    final c = await mountPanel(tester, core);
    await tester.tap(remove('Firefox — Work'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-remove-browser')));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Fixture encrypted save failed'),
      findsOneWidget,
    );
    expect(c.saved, isEmpty);
  });

  testWidgets('changed vault invalidates an open removal confirmation', (
    tester,
  ) async {
    final core = ConnectionsCore();
    final c = await mountPanel(tester, core);
    await tester.tap(remove('Firefox — Work'));
    await tester.pumpAndSettle();
    core.names = ['Firefox — Work'];
    await c.accept({...core.data, 'path': '/tmp/other-browser-fixture.kdbx'});
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-remove-browser')));
    await tester.pumpAndSettle();
    expect(
      core.calls.where((call) => call.$1 == 'browser_connection_remove'),
      isEmpty,
    );
    expect(core.names, ['Firefox — Work']);
  });

  testWidgets('locking clears names and late loads do not restore them', (
    tester,
  ) async {
    final core = ConnectionsCore();
    final c = await mountPanel(tester, core);
    final pending = Completer<dynamic>();
    core.pendingLoad = pending;
    await tester.tap(find.text('Refresh connections'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await c.lock();
    await tester.pump();
    pending.complete({
      'connections': [
        {'id': 'Old vault browser'},
      ],
    });
    await tester.pumpAndSettle();
    expect(
      find.text('Unlock a vault to manage its connected browsers.'),
      findsOneWidget,
    );
    expect(find.text('Old vault browser'), findsNothing);
    expect(find.text('Firefox — Work'), findsNothing);
  });

  testWidgets('empty state explains no browser is paired', (tester) async {
    await mountPanel(tester, ConnectionsCore()..names = []);
    expect(
      find.text('No browsers are connected to this vault.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'Browser Settings contains usable connections at 125% in a short window',
    (tester) async {
      const channel = MethodChannel('rw_pass/desktop');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => true);
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      tester.view.physicalSize = const Size(650, 460);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({'desktopUiScalePercent': 125});
      final core = ConnectionsCore();
      final c = ConnectionsController(core);
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await chooseTab(tester, 'Browser');
      final browserScroll = find
          .descendant(
            of: find.byKey(const ValueKey('browser-settings-scroll')),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('Unlock a vault to manage its connected browsers.'),
        100,
        scrollable: browserScroll,
      );
      expect(
        core.calls.where((call) => call.$1 == 'browser_connections'),
        isEmpty,
      );
      await c.accept(fixture());
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        remove('Firefox — Work'),
        100,
        scrollable: browserScroll,
      );
      expect(remove('Firefox — Work').hitTestable(), findsOneWidget);
      await tester.tap(remove('Firefox — Work'));
      await tester.pumpAndSettle();
      final confirm = find.byKey(const ValueKey('confirm-remove-browser'));
      expect(confirm.hitTestable(), findsOneWidget);
      final rect = tester.getRect(confirm);
      expect(rect.bottom, lessThanOrEqualTo(460));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );
}
