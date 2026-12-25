import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/entry_count_badge.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/mcp_service.dart';
import 'package:rw_pass/mcp_auto_type.dart';
import 'package:rw_pass/mcp_settings.dart';
import 'package:rw_pass/models.dart';
import 'package:rw_pass/vault_controller.dart';
import 'desktop_scale_test.dart' show NoNativePlatform;
import 'widget_test.dart' show FakeCore;

Map<String, dynamic> _fixture() => {
  'path': 'synthetic.kdbx',
  'name': 'Demo',
  'session_id': 'fixture',
  'groups': [
    <String, dynamic>{'id': 'root', 'name': 'Home'},
  ],
  'entries': [
    {
      'id': 'a',
      'group_id': 'root',
      'title': 'Example',
      'password': 'private value',
      'notes': 'private note',
      'mcp': {'allowed': true, 'mode': 'allow'},
    },
    {
      'id': 'b',
      'group_id': 'root',
      'title': 'Excluded entry',
      'mcp': {'mode': 'deny'},
    },
  ],
};

void main() {
  testWidgets(
    'MCP settings expose the server and command without vault contents',
    (tester) async {
      final core = FakeCore()..data = _fixture();
      final c = VaultController(core: core)..vault = Vault(core.data);
      final service = McpService(c, (_, _) async => false);
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: McpSettings(service))),
      );
      expect(find.text('Enable local MCP server'), findsOneWidget);
      expect(find.byTooltip('Copy command'), findsOneWidget);
      expect(find.text('Example'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Shared only'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      service.dispose();
      c.dispose();
    },
  );

  testWidgets(
    'Sidebar actions and Edit entry control MCP access independently',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1200, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final core = FakeCore()..data = _fixture();
      final c = VaultController(core: core, platform: NoNativePlatform());
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      await c.accept(core.data);
      await tester.pumpAndSettle();
      Finder key(String id) => find.byKey(ValueKey(id));
      Future<void> rightClick(String id) async {
        await tester.tapAt(
          tester.getCenter(key(id)),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
      }

      Future<void> press(String label) async {
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      expect(key('entry-header-mcp'), findsOneWidget);
      expect(tester.widget<Icon>(key('entry-mcp-a')).icon, Icons.hub_outlined);
      expect(
        tester.widget<Icon>(key('entry-mcp-b')).icon,
        Icons.remove_rounded,
      );
      expect(key('group-mcp-root'), findsNothing);
      await rightClick('group-root');
      await press('Share with MCP…');
      expect(core.requests, isNot(contains('mcp_access')));
      await press('Share folder');
      expect(core.arguments.last, {
        'kind': 'group',
        'id': 'root',
        'mode': 'allow',
        'session_id': 'fixture',
      });
      core.data['groups'][0]['mcp'] = {'allowed': true, 'mode': 'allow'};
      await c.accept(core.data);
      await tester.pumpAndSettle();
      final badge = find.descendant(
        of: key('group-root'),
        matching: find.byType(EntryCountBadge),
      );
      expect(
        tester.getRect(key('group-mcp-root')).right,
        lessThan(tester.getRect(badge).left),
      );
      await rightClick('group-root');
      await press('Exclude from MCP');
      expect(core.arguments.last['mode'], 'deny');
      await rightClick('entry-a');
      await press('Edit entry');
      expect(find.text('Always shared'), findsOneWidget);
      await press('Off');
      expect(find.text('Always private'), findsOneWidget);
      await press('Cancel');
      expect(core.requests.where((op) => op == 'mcp_access'), hasLength(2));
      await rightClick('entry-a');
      await press('Edit entry');
      await press('Folder');
      expect(find.text('Shared via folder'), findsOneWidget);
      if (McpAutoType.supported) {
        await press('Type only');
        expect(find.text('Auto-Type only'), findsOneWidget);
        await tester.tap(key('auto-type-pattern'));
        await tester.pumpAndSettle();
        await press('Custom sequence…');
        await tester.enterText(key('custom-auto-type'), '{USERNAME}{ENTER}');
        await press('Save entry');
        expect(
          find.textContaining('Invalid Auto-Type sequence'),
          findsOneWidget,
        );
        await tester.enterText(
          key('custom-auto-type'),
          '{username}{tab}{password}',
        );
        await press('Save entry');
        expect(core.arguments.last['mode'], 'type');
        expect(
          core.arguments.last['entry']['auto_type_edit'],
          '{USERNAME}{TAB}{PASSWORD}',
        );
        await rightClick('entry-a');
        await press('Edit entry');
      }
      await press('Off');
      await press('Save entry');
      expect(core.requests.last, 'mcp_access');
      expect(core.arguments.last['mode'], 'deny');
      expect(core.arguments.last['entry']['id'], 'a');
      expect(core.arguments.last['entry']['title'], 'Example');
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets('Cancelling a pending grant dismisses only the approval dialog', (
    tester,
  ) async {
    final cancel = Completer<void>();
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('Vault'))),
    );
    final context = tester.element(find.text('Vault'));
    final grant = confirmMcp(
      context,
      Vault(_fixture()),
      'Demo agent',
      cancel.future,
    );
    await tester.pumpAndSettle();
    expect(find.text('Allow for this session'), findsOneWidget);
    expect(find.text('private value'), findsNothing);
    cancel.complete();
    await tester.pumpAndSettle();
    expect(await grant, isFalse);
    expect(find.text('Vault'), findsOneWidget);
    final approved = confirmMcp(
      context,
      Vault(_fixture()),
      'Demo agent',
      Completer<void>().future,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow for this session'));
    await tester.pumpAndSettle();
    expect(await approved, isTrue);
  });
}
