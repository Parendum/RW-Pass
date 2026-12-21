import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/browser_approval_dialog.dart';
import 'package:rw_pass/browser_extension.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/models.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/official_browser_service.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

const safeEntry = {
  'id': 'entry-one',
  'title': 'Example login',
  'username': 'alice',
  'url': 'https://example.org',
  'has_totp': true,
};
Map<String, dynamic> vaultData({
  String path = '/disposable/browser.kdbx',
  String title = 'Example login',
}) => {
  'name': 'Browser fixture',
  'path': path,
  'groups': [
    {'id': 'root', 'name': 'Browser fixture', 'parent_id': null},
    {'id': 'work', 'name': 'Work', 'parent_id': 'root'},
  ],
  'entries': [
    {
      ...safeEntry,
      'title': title,
      'password': 'PRIVATE_FIXTURE_PASSWORD',
      'group_id': 'work',
    },
  ],
};

class BrowserCore implements VaultCore {
  final calls = <(String, Map<String, dynamic>)>[];
  Map<String, dynamic> data = vaultData();
  String kind = 'totp';
  Map<String, dynamic>? immediate;
  Map<String, dynamic> completion = {
    'success': 'true',
    'action': 'get-totp',
    'totp': '123456',
  };
  String syncState = 'unchanged';
  Completer<dynamic>? delayedRequest;
  Completer<dynamic>? delayedComplete;
  Map<String, dynamic> metadata() => {
    'token': 'one-use-token',
    'kind': kind,
    'action': kind,
    'database_name': 'Browser fixture',
    'origin': 'https://example.org',
    'submit_origin': 'https://example.org',
    'entries': kind == 'totp' ? [safeEntry] : [],
    'username': 'alice',
    'title': 'New browser login',
    'update': false,
    'group_id': 'work',
    'group_name': 'Browser created group',
  };
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    calls.add((
      op,
      Map<String, dynamic>.from(jsonDecode(jsonEncode(args)) as Map),
    ));
    if (op == 'browser_request') {
      return delayedRequest?.future ??
          (immediate == null
              ? {'approval': metadata()}
              : {'response': immediate});
    }
    if (op == 'browser_complete') {
      return delayedComplete?.future ??
          {
            'response': args['approved'] == true
                ? completion
                : {'success': 'false', 'errorCode': 6, 'error': 'Denied'},
          };
    }
    if (op == 'sync') return {'state': syncState, 'vault': data};
    if (op == 'list') return data;
    if (op == 'status') return {'unlocked': true, 'dirty': false};
    return null;
  }

  @override
  void dispose() {}
}

class BrowserNoNative extends PlatformService {
  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? args]) async =>
      (method.endsWith('Status') ? {'available': false} : false) as T?;
}

class SaveNotifyingController extends VaultController {
  SaveNotifyingController(BrowserCore engine)
    : super(core: engine, platform: BrowserNoNative());
  final saved = <(int?, String?)>[];
  @override
  void notifyLocalSave({int? session, String? path}) {
    saved.add((session, path));
  }
}

Future<(VaultController, OfficialBrowserService, BrowserCore)> serviceFixture({
  BrowserCore? core,
  Duration timeout = const Duration(seconds: 50),
  Duration coreTimeout = const Duration(seconds: 15),
}) async {
  final engine = core ?? BrowserCore();
  final c = VaultController(core: engine, platform: BrowserNoNative());
  await c.initialize();
  c.vault = Vault(engine.data);
  c.browserEnabled = true;
  c.browserExtension = BrowserExtension.both;
  final service = OfficialBrowserService(
    c,
    requestTimeout: timeout,
    coreTimeout: coreTimeout,
  );
  addTearDown(() {
    service.dispose();
    c.dispose();
  });
  return (c, service, engine);
}

Map<String, dynamic> get protocol => {
  'action': 'get-logins',
  'url': 'https://example.org',
  'submitUrl': 'https://example.org',
};
Map<String, dynamic> get identity => {
  'id': 'paired-browser',
  'key': 'PUBLIC_ASSOCIATION_KEY',
};

Map<String, dynamic> get matchingLogins => {
  'success': 'true',
  'action': 'get-logins',
  'entries': [
    {
      'uuid': 'entry-one',
      'name': 'Personal account',
      'login': 'alice',
      'password': 'PERSONAL_FIXTURE_PASSWORD',
      'totp': '123456',
    },
    {
      'uuid': 'entry-two',
      'name': 'Work account',
      'login': 'alice@work.example',
      'password': 'WORK_FIXTURE_PASSWORD',
    },
  ],
};

Future<BrowserApproval> openApproval(
  WidgetTester tester,
  String kind, {
  Map<String, dynamic> extra = const {},
  ValueChanged<Map<String, dynamic>?>? onResult,
}) async {
  final active = ValueNotifier(true);
  final approval = BrowserApproval(
    data: {...BrowserCore().metadata(), 'kind': kind, ...extra},
    groups: Vault(vaultData()).groups,
    active: active,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final result = await showBrowserApprovalDialog(context, approval);
              onResult?.call(result);
            },
            child: const Text('Request'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Request'));
  await tester.pumpAndSettle();
  addTearDown(active.dispose);
  return approval;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'only approved successfully saved browser writes schedule sync',
    () async {
      for (final scenario in [
        (true, 'true'),
        (true, 'false'),
        (false, 'true'),
      ]) {
        final core = BrowserCore()
          ..kind = 'save'
          ..completion = {'success': scenario.$2};
        final c = SaveNotifyingController(core);
        await c.initialize();
        c.vault = Vault(core.data);
        c.browserEnabled = true;
        c.browserExtension = BrowserExtension.both;
        final service = OfficialBrowserService(c);
        try {
          await service.handle(
            protocol,
            association: identity,
            approve: (_) async => {'approved': scenario.$1},
          );
          expect(
            c.saved,
            scenario.$1 && scenario.$2 == 'true'
                ? [(c.sessionRevision, c.vault!.path)]
                : isEmpty,
          );
        } finally {
          service.dispose();
          c.dispose();
        }
      }
    },
  );

  test(
    'extension modes persist, migrate safely and retain master enable state',
    () async {
      final c = VaultController(
        core: BrowserCore(),
        platform: BrowserNoNative(),
      );
      await c.initialize();
      expect(c.browserExtension, BrowserExtension.rwPass);
      final first = c.setBrowserIntegration(
        enabled: true,
        extension: BrowserExtension.keepassxc,
      );
      final last = c.setBrowserIntegration(extension: BrowserExtension.both);
      expect(c.browserEnabled, isTrue);
      expect(c.browserExtension, BrowserExtension.both);
      await Future.wait([first, last]);
      expect(c.preferences!.getString('browserExtension'), 'both');
      expect(c.preferences!.getBool('browserEnabled'), isTrue);
      final reopened = VaultController(
        core: BrowserCore(),
        platform: BrowserNoNative(),
      );
      await reopened.initialize();
      expect(reopened.browserExtension, BrowserExtension.both);
      reopened.dispose();
      c.dispose();
      SharedPreferences.setMockInitialValues({'browserExtension': true});
      final malformed = VaultController(
        core: BrowserCore(),
        platform: BrowserNoNative(),
      );
      await malformed.initialize();
      expect(malformed.browserExtension, BrowserExtension.rwPass);
      malformed.dispose();
    },
  );

  test(
    'pairing forwards only reviewed name and refreshes encrypted association changes',
    () async {
      final core = BrowserCore()
        ..kind = 'associate'
        ..completion = {'success': 'true', 'id': 'paired-id'};
      final (c, service, _) = await serviceFixture(core: core);
      final response = await service.handle(
        {'action': 'associate', 'idKey': 'IMMUTABLE_PUBLIC_KEY'},
        approve: (approval) async {
          expect(
            approval.data.toString(),
            isNot(contains('IMMUTABLE_PUBLIC_KEY')),
          );
          return {
            'approved': true,
            'name': 'Firefox work',
            'password': 'REJECT_INJECTION',
          };
        },
      );
      expect(response['id'], 'paired-id');
      expect(core.calls.first.$2['request']['idKey'], 'IMMUTABLE_PUBLIC_KEY');
      expect(
        core.calls.firstWhere((call) => call.$1 == 'browser_complete').$2,
        {'token': 'one-use-token', 'approved': true, 'name': 'Firefox work'},
      );
      expect(core.calls.any((call) => call.$1 == 'list'), isTrue);
      expect(c.vault, isNotNull);
    },
  );

  test(
    'authenticated login matches reach the browser chooser without an app approval',
    () async {
      final core = BrowserCore()..immediate = matchingLogins;
      final (c, service, _) = await serviceFixture(core: core);
      var approvals = 0;
      final response = await service.handle(
        protocol,
        association: identity,
        approve: (_) async {
          approvals++;
          throw StateError('Login retrieval must keep the browser foreground.');
        },
      );
      expect(response, matchingLogins);
      expect((response['entries'] as List), hasLength(2));
      expect(approvals, 0);
      expect(core.calls.first.$2['association'], identity);
      expect(core.calls.map((call) => call.$1), ['browser_request']);
      expect(
        c.vault!.entries.single.data.toString(),
        isNot(contains('WORK_FIXTURE_PASSWORD')),
      );
    },
  );

  for (final change in ['lock', 'mode', 'vault', 'snapshot']) {
    test(
      '$change cancels a delayed direct login reply without prompting',
      () async {
        final gate = Completer<dynamic>();
        final core = BrowserCore()..delayedRequest = gate;
        final (c, service, _) = await serviceFixture(core: core);
        var approvals = 0;
        final response = service.handle(
          protocol,
          association: identity,
          approve: (_) async {
            approvals++;
            return {'approved': true};
          },
        );
        final failed = expectLater(
          response,
          throwsA(
            isA<BrowserRequestError>().having(
              (error) => error.code,
              'code',
              'request_cancelled',
            ),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        if (change == 'lock') {
          await c.lock();
        }
        if (change == 'mode') {
          await c.setBrowserIntegration(extension: BrowserExtension.rwPass);
        }
        if (change == 'vault') {
          await c.accept(vaultData(path: '/disposable/other.kdbx'));
        }
        if (change == 'snapshot') {
          await c.accept(vaultData(title: 'Changed login'));
        }
        gate.complete({'response': matchingLogins});
        await failed;
        expect(approvals, 0);
        expect(
          core.calls.any((call) => call.$1 == 'browser_complete'),
          isFalse,
        );
      },
    );
  }

  test('obsolete app-side fill approval schema fails closed', () async {
    final core = BrowserCore()..kind = 'fill';
    final (_, service, _) = await serviceFixture(core: core);
    var approvals = 0;
    await expectLater(
      service.handle(
        protocol,
        association: identity,
        approve: (_) async {
          approvals++;
          return {'approved': true};
        },
      ),
      throwsA(
        isA<BrowserRequestError>().having(
          (error) => error.code,
          'code',
          'unsupported_request',
        ),
      ),
    );
    expect(approvals, 0);
    expect(core.calls.any((call) => call.$1 == 'browser_complete'), isFalse);
  });

  test('deny consumes token without releasing credentials', () async {
    final (_, service, core) = await serviceFixture();
    final response = await service.handle(
      protocol,
      association: identity,
      approve: (_) async => {
        'approved': false,
        'entry_ids': ['entry-one'],
      },
    );
    expect(response['success'], 'false');
    expect(response.containsKey('entries'), isFalse);
    expect(core.calls.last.$2, {'token': 'one-use-token', 'approved': false});
  });

  test(
    'save completion uses reviewed destination and refreshes authorized changes even after save failure',
    () async {
      final core = BrowserCore()
        ..kind = 'save'
        ..completion = {
          'success': 'false',
          'errorCode': 6,
          'error': 'Encrypted save conflict',
        }
        ..data = vaultData(title: 'Authorized dirty edit');
      final (c, service, _) = await serviceFixture(core: core);
      final response = await service.handle(
        {'action': 'set-login', 'password': 'NEW_PRIVATE_FIXTURE_PASSWORD'},
        association: identity,
        approve: (approval) async => {
          'approved': true,
          'title': 'Reviewed title',
          'group_id': 'root',
        },
      );
      expect(response['errorCode'], 6);
      expect(
        core.calls
            .firstWhere((call) => call.$1 == 'browser_complete')
            .$2['group_id'],
        'root',
      );
      expect(c.vault!.entries.single.title, 'Authorized dirty edit');
      expect(response.containsKey('vault'), isFalse);
    },
  );

  test(
    'fresh TOTP requires approval and cannot receive injected entry ID',
    () async {
      final core = BrowserCore()
        ..kind = 'totp'
        ..completion = {'success': 'true', 'totp': '654321'};
      final (_, service, _) = await serviceFixture(core: core);
      final response = await service.handle(
        {'action': 'get-totp', 'uuid': 'entry-one'},
        association: identity,
        approve: (_) async => {
          'approved': true,
          'entry_ids': ['different-entry'],
        },
      );
      expect(response['totp'], '654321');
      expect(core.calls.last.$2, {'token': 'one-use-token', 'approved': true});
    },
  );

  test(
    'authenticated group metadata is read-only without an extra approval',
    () async {
      final groups = {
        'success': 'true',
        'groups': {'name': 'Root', 'uuid': 'root', 'groups': []},
      };
      final core = BrowserCore()..immediate = groups;
      final (_, service, _) = await serviceFixture(core: core);
      final response = await service.handle(
        {'action': 'get-database-groups'},
        association: identity,
        approve: (_) async => throw StateError(
          'Must not prompt for authenticated group metadata.',
        ),
      );
      expect(response, groups);
      expect(core.calls.map((call) => call.$1), ['browser_request']);
    },
  );

  for (final outcome in ['unchanged', 'uploaded', 'downloaded']) {
    test('Pending login lookup across an SFTP $outcome result', () async {
      final (c, service, core) = await serviceFixture();
      await c.accept(core.data);
      c.configureSftp({
        'host': 'sftp.invalid',
        'username': 'tester',
        'remote_path': '/vault.kdbx',
        'host_key_sha256': 'SHA256:test',
      }, cachePath: c.vault!.path);
      core.syncState = outcome;
      core.delayedRequest = Completer<dynamic>();
      final response = service.handle(
        protocol,
        association: identity,
        approve: (_) async => fail('Unexpected approval'),
      );
      expect(await c.synchronize(), isTrue);
      core.delayedRequest!.complete({
        'response': {'success': 'true'},
      });
      if (outcome == 'downloaded') {
        await expectLater(
          response,
          throwsA(
            isA<BrowserRequestError>().having(
              (error) => error.code,
              'code',
              'request_cancelled',
            ),
          ),
        );
      } else {
        expect((await response)['success'], 'true');
        expect(core.calls.any((call) => call.$1 == 'browser_cancel'), isFalse);
      }
    });
  }

  test(
    'busy vault status polling never queues a core request or approval',
    () async {
      final (c, service, core) = await serviceFixture();
      c.busy = true;
      await expectLater(
        service.handle({
          'action': 'get-databasehash',
        }, approve: (_) async => null),
        throwsA(
          isA<BrowserRequestError>().having(
            (error) => error.code,
            'code',
            'browser_busy',
          ),
        ),
      );
      expect(core.calls, isEmpty);
      c.busy = false;
    },
  );

  test('locked and disallowed modes never call the core', () async {
    final (c, service, core) = await serviceFixture();
    await c.setBrowserIntegration(extension: BrowserExtension.rwPass);
    await expectLater(
      service.handle(protocol, approve: (_) async => null),
      throwsA(isA<BrowserRequestError>()),
    );
    expect(core.calls, isEmpty);
    c.vault = null;
    await expectLater(
      service.handle(protocol, approve: (_) async => null),
      throwsA(isA<BrowserRequestError>()),
    );
  });

  for (final change in ['lock', 'mode', 'vault']) {
    test(
      '$change cancels pending approval before completion can release or write',
      () async {
        final (c, service, core) = await serviceFixture();
        final decision = Completer<Map<String, dynamic>?>();
        BrowserApproval? pending;
        final response = service.handle(
          protocol,
          association: identity,
          approve: (approval) {
            pending = approval;
            return decision.future;
          },
        );
        final failed = expectLater(
          response,
          throwsA(isA<BrowserRequestError>()),
        );
        await Future<void>.delayed(Duration.zero);
        expect(pending?.active.value, isTrue);
        if (change == 'lock') {
          await c.lock();
        }
        if (change == 'mode') {
          await c.setBrowserIntegration(extension: BrowserExtension.rwPass);
        }
        if (change == 'vault') {
          await c.accept(vaultData(path: '/disposable/other.kdbx'));
        }
        expect(pending?.active.value, isFalse);
        decision.complete({
          'approved': true,
          'entry_ids': ['entry-one'],
        });
        await failed;
        expect(core.calls.any((call) => call.$1 == 'browser_cancel'), isTrue);
        expect(
          core.calls.any((call) => call.$1 == 'browser_complete'),
          isFalse,
        );
      },
    );
  }

  test('late completion is discarded after vault switch', () async {
    final core = BrowserCore()..delayedComplete = Completer<dynamic>();
    final (c, service, _) = await serviceFixture(core: core);
    final response = service.handle(
      protocol,
      approve: (_) async => {
        'approved': true,
        'entry_ids': ['entry-one'],
      },
    );
    final failed = expectLater(response, throwsA(isA<BrowserRequestError>()));
    await Future<void>.delayed(Duration.zero);
    expect(core.calls.last.$1, 'browser_complete');
    await c.accept(vaultData(path: '/disposable/new.kdbx'));
    core.delayedComplete!.complete({'response': core.completion});
    await failed;
    expect(c.vault!.path, '/disposable/new.kdbx');
  });

  for (final changedVault in [false, true]) {
    test(
      'timed-out authorized save refreshes only its vault (switched: $changedVault)',
      () async {
        final core = BrowserCore()
          ..kind = 'save'
          ..delayedComplete = Completer<dynamic>();
        final (c, service, _) = await serviceFixture(
          core: core,
          coreTimeout: const Duration(milliseconds: 20),
        );
        await expectLater(
          service.handle(protocol, approve: (_) async => {'approved': true}),
          throwsA(
            isA<BrowserRequestError>().having(
              (error) => error.code,
              'code',
              'request_expired',
            ),
          ),
        );
        expect(core.calls.where((call) => call.$1 == 'list'), isEmpty);
        await c.setBrowserIntegration(extension: BrowserExtension.rwPass);
        if (changedVault) {
          await c.accept(vaultData(path: '/disposable/new.kdbx'));
        }
        core.data = vaultData(title: 'Authorized late save');
        core.delayedComplete!.complete({
          'response': {'success': 'false', 'error': 'Save conflict'},
        });
        // Drain the late completion, list and preference-write continuations.
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(c.browserExtension, BrowserExtension.rwPass);
        expect(
          core.calls.where((call) => call.$1 == 'list').length,
          changedVault ? 0 : 1,
        );
        expect(
          c.vault!.entries.single.title,
          changedVault ? 'Example login' : 'Authorized late save',
        );
      },
    );
  }

  test(
    'request expiry cancels token and stale work cannot approve a later request',
    () async {
      final gate = Completer<dynamic>();
      final core = BrowserCore()..delayedRequest = gate;
      final (_, service, _) = await serviceFixture(
        core: core,
        timeout: const Duration(milliseconds: 20),
      );
      var prompts = 0;
      await expectLater(
        service.handle(
          protocol,
          approve: (_) async {
            prompts++;
            return {'approved': true};
          },
        ),
        throwsA(
          isA<BrowserRequestError>().having(
            (error) => error.code,
            'code',
            'request_expired',
          ),
        ),
      );
      core.delayedRequest = null;
      core.immediate = {'success': 'true', 'hash': 'current-hash'};
      expect(
        (await service.handle({
          'action': 'get-databasehash',
        }, approve: (_) async => null))['hash'],
        'current-hash',
      );
      gate.complete({'approval': core.metadata()});
      await Future<void>.delayed(Duration.zero);
      expect(prompts, 0);
      expect(core.calls.where((call) => call.$1 == 'browser_cancel').length, 1);
    },
  );

  test('core token expiry/replay remains a plain protocol error', () async {
    final core = BrowserCore()
      ..completion = {
        'success': 'false',
        'errorCode': 12,
        'error': 'Approval expired',
      };
    final (_, service, _) = await serviceFixture(core: core);
    final result = await service.handle(
      protocol,
      approve: (_) async => {
        'approved': true,
        'entry_ids': ['entry-one'],
      },
    );
    expect(result['errorCode'], 12);
    expect(result.containsKey('entries'), isFalse);
  });

  testWidgets('pairing requires a nonempty reviewed name', (tester) async {
    Map<String, dynamic>? decision;
    await openApproval(
      tester,
      'associate',
      onResult: (value) => decision = value,
    );
    await tester.enterText(
      find.byKey(const ValueKey('browser-connection-name')),
      '',
    );
    await tester.tap(find.byKey(const ValueKey('official-browser-approve')));
    await tester.pumpAndSettle();
    expect(find.text('Enter a connection name.'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('browser-connection-name')),
      'Firefox personal',
    );
    await tester.tap(find.byKey(const ValueKey('official-browser-approve')));
    await tester.pumpAndSettle();
    expect(decision, {'approved': true, 'name': 'Firefox personal'});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'pairing explains browser-side account choice and which requests need approval',
    (tester) async {
      await openApproval(tester, 'associate');
      expect(
        find.textContaining('Choose the login in your browser'),
        findsOneWidget,
      );
      expect(
        find.textContaining('matching logins and their current one-time codes'),
        findsOneWidget,
      );
      expect(
        find.textContaining('requesting a fresh one-time code separately'),
        findsOneWidget,
      );
      expect(find.byType(RadioListTile<String>), findsNothing);
      await tester.tap(find.byKey(const ValueKey('official-browser-deny')));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'save review hides password, honors requested group and explicit root selection',
    (tester) async {
      Map<String, dynamic>? decision;
      await openApproval(
        tester,
        'save',
        extra: {'group_id': 'work'},
        onResult: (value) => decision = value,
      );
      final group = find.byKey(const ValueKey('browser-login-group'));
      expect(
        tester.widget<DropdownButtonFormField<String>>(group).initialValue,
        'work',
      );
      expect(find.text('••••••••'), findsOneWidget);
      expect(find.text('PRIVATE_FIXTURE_PASSWORD'), findsNothing);
      await tester.ensureVisible(group);
      await tester.tap(group);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Vault root').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('official-browser-approve')));
      await tester.pumpAndSettle();
      expect(decision?['group_id'], 'root');
      expect(decision?['title'], 'New browser login');
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'update review preserves title and group; OTP requires explicit confirmation',
    (tester) async {
      Map<String, dynamic>? decision;
      await openApproval(
        tester,
        'save',
        extra: {
          'update': true,
          'title': 'Existing title',
          'entries': [safeEntry],
        },
        onResult: (value) => decision = value,
      );
      expect(find.text('Update browser login?'), findsOneWidget);
      expect(find.byKey(const ValueKey('browser-login-group')), findsNothing);
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('browser-login-title')),
            )
            .enabled,
        isFalse,
      );
      await tester.tap(find.byKey(const ValueKey('official-browser-approve')));
      await tester.pumpAndSettle();
      expect(decision, {'approved': true});
      await tester.pumpWidget(const SizedBox());
      await openApproval(
        tester,
        'totp',
        extra: {
          'entries': [safeEntry],
        },
        onResult: (value) => decision = value,
      );
      expect(find.text('Share one-time code?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('official-browser-deny')));
      await tester.pumpAndSettle();
      expect(decision, {'approved': false});
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'invalidated approval closes itself without popping a newer route',
    (tester) async {
      final approval = await openApproval(tester, 'associate');
      expect(find.byType(BrowserApprovalDialog), findsOneWidget);
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(BrowserApprovalDialog)),
          builder: (context) => AlertDialog(
            title: const Text('Newer screen'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close newer screen'),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      (approval.active as ValueNotifier<bool>).value = false;
      await tester.pumpAndSettle();
      expect(find.byType(BrowserApprovalDialog), findsNothing);
      expect(find.text('Newer screen'), findsOneWidget);
      await tester.tap(find.text('Close newer screen'));
      await tester.pumpAndSettle();
      expect(find.text('Request'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'TOTP approval identifies saved website without claiming a current browser origin',
    (tester) async {
      await openApproval(
        tester,
        'totp',
        extra: {
          'entries': [safeEntry],
          'origin': null,
          'submit_origin': null,
        },
      );
      expect(find.text('Saved website'), findsOneWidget);
      expect(find.text('Website'), findsNothing);
      expect(find.text('https://example.org'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('official-browser-deny')));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'settings offer Both and persist mode without enabling browser access',
    (tester) async {
      final c = VaultController(
        core: BrowserCore(),
        platform: BrowserNoNative(),
      );
      await tester.pumpWidget(RWPassApp(controller: c));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Settings'));
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Browser'));
      await tester.pumpAndSettle();
      final mode = find.byKey(const ValueKey('browser-extension-mode'));
      await tester.scrollUntilVisible(
        mode,
        180,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('browser-settings-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(mode);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Both').last);
      await tester.pumpAndSettle();
      expect(c.browserExtension, BrowserExtension.both);
      expect(c.browserEnabled, isFalse);
      expect(c.preferences!.getString('browserExtension'), 'both');
      expect(
        find.textContaining('RW Pass Browser shows matching logins'),
        findsOneWidget,
      );
      expect(
        find.textContaining('approve each fill in the app'),
        findsOneWidget,
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );
}
