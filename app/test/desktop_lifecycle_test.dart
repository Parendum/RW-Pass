import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rw_pass/browser_bridge.dart';
import 'package:rw_pass/browser_extension.dart';
import 'package:rw_pass/main.dart';
import 'package:rw_pass/models.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'widget_test.dart' show FakeCore, fixture;

class IsolatedBridge extends BrowserBridge {
  Future<void> Function()? unlock;
  KeePassxcRequest? official;
  Future<Map<String, dynamic>?> Function(String)? fill;
  int starts = 0;
  @override
  Future<void> start({
    required Future<Map<String, dynamic>?> Function(String) onFill,
    KeePassxcRequest? onKeePassxc,
    Future<void> Function()? onUnlockRequested,
    BrowserExtension extension = BrowserExtension.rwPass,
  }) async {
    starts++;
    unlock = onUnlockRequested;
    official = onKeePassxc;
    fill = onFill;
  }

  @override
  Future<void> stop() async {}
}

class BrokenLockCore extends FakeCore {
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (op == 'status') throw StateError('Fixture storage failure');
    return super.call(op, args);
  }
}

class DelayedSaveCore extends FakeCore {
  final saveStarted = Completer<void>();
  final saveFinished = Completer<void>();
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (op == 'status') return {'unlocked': true, 'dirty': true};
    if (op == 'save') {
      requests.add(op);
      saveStarted.complete();
      await saveFinished.future;
      return data;
    }
    return super.call(op, args);
  }
}

Future<void> nativeEvent(String event) async {
  final done = Completer<void>();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        'rw_pass/desktop',
        const StandardMethodCodec().encodeMethodCall(MethodCall(event)),
        (_) => done.complete(),
      );
  await done.future;
}

Future<void> lifecycleEvent(AppLifecycleState state) async {
  // Use the platform channel so Flutter inserts valid intermediate states.
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        SystemChannels.lifecycle.name,
        const StringCodec().encodeMessage(state.toString()),
        (_) {},
      );
}

void desktopTest(String description, WidgetTesterCallback body) => testWidgets(
  description,
  body,
  variant: const TargetPlatformVariant({TargetPlatform.linux}),
);

void main() {
  const channel = MethodChannel('rw_pass/desktop');
  final calls = <MethodCall>[];
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'browserEnabled': true,
      'browserExtension': 'keepassxc',
      'lastPath': '/tmp/disposable-tray-test.kdbx',
    });
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, (call) async {
          if (call.method.endsWith('Status')) return {'available': false};
          if (call.method == 'hasUnlockSecret') return false;
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformService.channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets(
    'macOS occlusion does not lock or restart the unlocked browser bridge',
    (tester) async {
      final core = FakeCore();
      final c = VaultController(core: core);
      final bridge = IsolatedBridge();
      await tester.pumpWidget(
        MaterialApp(home: VaultHome(controller: c, browserBridge: bridge)),
      );
      await tester.pumpAndSettle();
      await c.accept(fixture());
      await tester.pumpAndSettle();
      final starts = bridge.starts;
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        await lifecycleEvent(state);
        await tester.pumpAndSettle();
        expect(c.vault, isNotNull);
        expect(core.requests, isNot(contains('lock')));
        expect(bridge.starts, starts);
      }
      await lifecycleEvent(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );

  for (final enabled in [true, false]) {
    testWidgets(
      'macOS native backgrounding after occlusion respects lock preference $enabled',
      (tester) async {
        final core = FakeCore();
        final c = VaultController(core: core);
        await tester.pumpWidget(
          MaterialApp(
            home: VaultHome(controller: c, browserBridge: IsolatedBridge()),
          ),
        );
        await tester.pumpAndSettle();
        c.backgroundLock = enabled;
        await c.accept(fixture());
        await tester.pumpAndSettle();
        await lifecycleEvent(AppLifecycleState.hidden);
        await tester.pumpAndSettle();
        expect(c.vault, isNotNull);
        await nativeEvent('backgrounded');
        await tester.pumpAndSettle();
        expect(c.vault == null, enabled);
        expect(core.requests.contains('lock'), enabled);
        if (!enabled) {
          await nativeEvent('lock');
          await tester.pumpAndSettle();
          expect(c.vault, isNull);
          expect(core.requests.where((request) => request == 'lock'), hasLength(1));
        }
        await lifecycleEvent(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        c.dispose();
      },
      variant: const TargetPlatformVariant({TargetPlatform.macOS}),
    );
  }

  testWidgets(
    'other platforms retain Flutter hidden background locking',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final core = FakeCore();
      final c = VaultController(core: core);
      await tester.pumpWidget(
        MaterialApp(
          home: VaultHome(controller: c, browserBridge: IsolatedBridge()),
        ),
      );
      await tester.pumpAndSettle();
      await c.accept(fixture());
      await tester.pumpAndSettle();
      await lifecycleEvent(AppLifecycleState.hidden);
      await tester.pumpAndSettle();
      expect(c.vault, isNull);
      expect(core.requests, contains('lock'));
      await lifecycleEvent(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.windows,
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  desktopTest('locked bridge raises once and never stacks password dialogs', (
    tester,
  ) async {
    final c = VaultController(core: FakeCore());
    final bridge = IsolatedBridge();
    await tester.pumpWidget(
      MaterialApp(
        home: VaultHome(controller: c, browserBridge: bridge),
      ),
    );
    await tester.pumpAndSettle();
    expect(bridge.starts, greaterThan(0));
    expect(c.vault, isNull);
    expect(calls.where((c) => c.method == 'show'), isEmpty);
    await bridge.unlock!();
    await tester.pumpAndSettle();
    expect(find.text('Unlock your vault'), findsOneWidget);
    expect(calls.where((c) => c.method == 'show'), hasLength(1));
    await bridge.unlock!();
    await tester.pumpAndSettle();
    expect(find.text('Unlock your vault'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Unlock your vault'), findsNothing);
    c.vault = Vault(fixture());
    final count = calls.where((c) => c.method == 'show').length;
    await bridge.unlock!();
    expect(calls.where((c) => c.method == 'show'), hasLength(count));
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  desktopTest('tray quit locks before native exit and busy quit stays alive', (
    tester,
  ) async {
    final core = FakeCore();
    final c = VaultController(core: core);
    await tester.pumpWidget(
      MaterialApp(
        home: VaultHome(controller: c, browserBridge: IsolatedBridge()),
      ),
    );
    await tester.pumpAndSettle();
    c.busy = true;
    await nativeEvent('quit');
    // Busy progress intentionally animates until the held operation ends.
    await tester.pump(const Duration(milliseconds: 300));
    expect(calls.where((c) => c.method == 'quit'), isEmpty);
    c.busy = false;
    c.vault = Vault(fixture());
    await nativeEvent('quit');
    await tester.pumpAndSettle();
    expect(core.requests, contains('lock'));
    expect(c.vault, isNull);
    expect(calls.where((c) => c.method == 'quit'), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  desktopTest('failed secure lock prevents native quit', (tester) async {
    final c = VaultController(core: BrokenLockCore());
    await tester.pumpWidget(
      MaterialApp(
        home: VaultHome(controller: c, browserBridge: IsolatedBridge()),
      ),
    );
    await tester.pumpAndSettle();
    c.vault = Vault(fixture());
    await nativeEvent('quit');
    await tester.pumpAndSettle();
    expect(c.needsRecovery, isTrue);
    expect(calls.where((c) => c.method == 'quit'), isEmpty);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  desktopTest('concurrent tray and File Quit wait for one dirty save', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final shown = Completer<bool>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return call.method == 'show' ? shown.future : true;
        });
    final core = DelayedSaveCore();
    final c = VaultController(core: core);
    await tester.pumpWidget(
      MaterialApp(
        home: VaultHome(controller: c, browserBridge: IsolatedBridge()),
      ),
    );
    await tester.pumpAndSettle();
    await c.accept(fixture());
    await tester.pumpAndSettle();
    final quitting = nativeEvent('quit');
    await tester.pump();
    expect(calls.where((call) => call.method == 'show'), hasLength(1));
    await tester.tap(find.text('File'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Quit'));
    await tester.pump();
    expect(calls.where((call) => call.method == 'show'), hasLength(1));
    shown.complete(true);
    await tester.pump();
    await core.saveStarted.future;
    expect(calls.where((call) => call.method == 'quit'), isEmpty);
    expect(core.requests.where((request) => request == 'lock'), isEmpty);
    core.saveFinished.complete();
    await quitting;
    await tester.pumpAndSettle();
    expect(core.requests.where((request) => request == 'save'), hasLength(1));
    expect(core.requests.where((request) => request == 'lock'), hasLength(1));
    expect(calls.where((call) => call.method == 'quit'), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  desktopTest('own fill abandoned during focus never opens a stale approval', (
    tester,
  ) async {
    final shown = Completer<bool>();
    final c = VaultController(core: FakeCore());
    final bridge = IsolatedBridge();
    await tester.pumpWidget(
      MaterialApp(
        home: VaultHome(controller: c, browserBridge: bridge),
      ),
    );
    await tester.pumpAndSettle();
    await c.accept(fixture());
    await c.setBrowserIntegration(extension: BrowserExtension.rwPass);
    await tester.pumpAndSettle();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return call.method == 'show' ? shown.future : true;
        });
    final oldRequest = bridge.fill!('https://example.com');
    await tester.pump();
    // Both still allows own fills; the request revision, not just the mode's
    // permission, must invalidate the earlier in-flight focus operation.
    await c.setBrowserIntegration(extension: BrowserExtension.both);
    shown.complete(true);
    expect(await oldRequest, isNull);
    await tester.pumpAndSettle();
    expect(find.text('Allow browser autofill?'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  desktopTest(
    'disabled browser cannot open a late password dialog after focus',
    (tester) async {
      final shown = Completer<bool>();
      final c = VaultController(core: FakeCore());
      final bridge = IsolatedBridge();
      await tester.pumpWidget(
        MaterialApp(
          home: VaultHome(controller: c, browserBridge: bridge),
        ),
      );
      await tester.pumpAndSettle();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return call.method == 'show' ? shown.future : true;
          });
      final oldRequest = bridge.unlock!();
      await tester.pump();
      await c.setBrowserIntegration(enabled: false);
      shown.complete(true);
      await oldRequest;
      await tester.pumpAndSettle();
      expect(find.text('Unlock your vault'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    },
  );
}
