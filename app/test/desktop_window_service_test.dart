import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/desktop_window_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_scale_test.dart' show NoNativePlatform;
import 'widget_test.dart' show FakeCore;

const channel = MethodChannel('rw_pass/desktop');
final messenger =
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

Future<void> nativeEvent(String method) async {
  final result = await messenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(MethodCall(method)),
    null,
  );
  if (result != null) channel.codec.decodeEnvelope(result);
}

class DelayedWindowPreferences implements SharedPreferences {
  final values = <bool>[];
  final gates = <Completer<bool>>[];
  bool? stored;
  @override
  Future<bool> setBool(String key, bool value) async {
    expect(key, 'closeToTray');
    values.add(value);
    final gate = Completer<bool>();
    gates.add(gate);
    final result = await gate.future;
    stored = value;
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('desktop methods use native window contract only', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    final service = DesktopWindowService(platform: TargetPlatform.linux);
    addTearDown(service.dispose);
    expect(service.supported, isTrue);
    expect(await service.configure(closeToTray: false), isTrue);
    expect(await service.show(), isTrue);
    expect(await service.quit(), isTrue);
    expect(calls.map((call) => call.method), ['configure', 'show', 'quit']);
    expect(calls.first.arguments, {'closeToTray': false});
    expect(calls.skip(1).every((call) => call.arguments == null), isTrue);
  });

  test(
    'missing plugin, native failure and stalled call degrade safely',
    () async {
      final service = DesktopWindowService(
        platform: TargetPlatform.macOS,
        timeout: const Duration(milliseconds: 15),
      );
      addTearDown(service.dispose);
      expect(await service.configure(closeToTray: true), isFalse);
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'window_unavailable');
      });
      expect(await service.show(), isFalse);
      final stalled = Completer<bool>();
      messenger.setMockMethodCallHandler(channel, (_) => stalled.future);
      expect(await service.show(), isFalse);
      stalled.complete(true);
      service.dispose();
      expect(await service.quit(), isFalse);
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    test('mobile never configures desktop window ($platform)', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (_) async {
        calls++;
        return true;
      });
      final service = DesktopWindowService(platform: platform);
      addTearDown(service.dispose);
      expect(service.supported, isFalse);
      expect(await service.configure(closeToTray: true), isFalse);
      expect(await service.show(), isFalse);
      expect(await service.quit(), isFalse);
      expect(calls, 0);
    });
  }

  test(
    'native actions coalesce and serialize without blocking confirmed quit',
    () async {
      final locked = Completer<void>();
      final actions = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        actions.add('native:${call.method}');
        return true;
      });
      late DesktopWindowService service;
      service = DesktopWindowService(
        platform: TargetPlatform.windows,
        onLock: () async {
          actions.add('lock');
          await locked.future;
        },
        onQuit: () async {
          actions.add('confirm quit');
          expect(await service.quit(), isTrue);
        },
      );
      addTearDown(service.dispose);
      final first = nativeEvent('lock');
      final repeated = nativeEvent('lock');
      final quitting = nativeEvent('quit');
      await Future<void>.delayed(Duration.zero);
      expect(actions, ['lock']);
      locked.complete();
      await Future.wait([first, repeated, quitting]);
      expect(actions, ['lock', 'confirm quit', 'native:quit']);
    },
  );

  test('disposed service drops queued native actions', () async {
    final pending = Completer<void>();
    var quit = false;
    final service = DesktopWindowService(
      platform: TargetPlatform.linux,
      onLock: () => pending.future,
      onQuit: () => quit = true,
    );
    final locking = nativeEvent('lock');
    final quitting = nativeEvent('quit');
    await Future<void>.delayed(Duration.zero);
    service.dispose();
    pending.complete();
    await Future.wait([locking, quitting]);
    expect(quit, isFalse);
    expect(await service.show(), isFalse);
  });

  test('background events coalesce separately from explicit tray lock', () async {
    final backgroundFinished = Completer<void>();
    final actions = <String>[];
    final service = DesktopWindowService(
      platform: TargetPlatform.macOS,
      onBackgrounded: () async {
        actions.add('backgrounded');
        await backgroundFinished.future;
      },
      onLock: () => actions.add('lock'),
    );
    addTearDown(service.dispose);
    final first = nativeEvent('backgrounded');
    final repeated = nativeEvent('backgrounded');
    final manualLock = nativeEvent('lock');
    await Future<void>.delayed(Duration.zero);
    expect(actions, ['backgrounded']);
    backgroundFinished.complete();
    await Future.wait([first, repeated, manualLock]);
    expect(actions, ['backgrounded', 'lock']);
  });

  testWidgets(
    'dispose cancels all call deadlines and ignores late native replies',
    (tester) async {
      final requests = <Completer<bool>>[];
      messenger.setMockMethodCallHandler(channel, (_) {
        final pending = Completer<bool>();
        requests.add(pending);
        return pending.future;
      });
      final service = DesktopWindowService(platform: TargetPlatform.linux);
      final configuring = service.configure(closeToTray: true);
      final showing = service.show();
      final quitting = service.quit();
      await tester.pump();
      expect(requests, hasLength(3));
      service.dispose();
      expect(await Future.wait([configuring, showing, quitting]), [
        false,
        false,
        false,
      ]);
      requests[0].complete(true);
      requests[1].completeError(PlatformException(code: 'late_window_error'));
      // Leave the last native promise unresolved. No service timer may survive
      // widget-test teardown, and late errors from the others must be observed.
      await tester.pump();
      expect(await service.show(), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'close-to-tray defaults safely and persists only the boolean choice',
    () async {
      for (final stored in [null, 'damaged', false]) {
        SharedPreferences.setMockInitialValues({
          if (stored != null) 'closeToTray': stored,
        });
        final c = VaultController(
          core: FakeCore(),
          platform: NoNativePlatform(),
        );
        await c.initialize();
        expect(c.closeToTray, stored is bool ? stored : true);
        var changes = 0;
        c.addListener(() => changes++);
        final update = c.setCloseToTray(!c.closeToTray);
        expect(changes, 1);
        await update;
        expect(c.preferences!.getBool('closeToTray'), c.closeToTray);
        final saved = c.closeToTray;
        c.dispose();
        final reopened = VaultController(
          core: FakeCore(),
          platform: NoNativePlatform(),
        );
        await reopened.initialize();
        expect(reopened.closeToTray, saved);
        expect(reopened.preferences!.getKeys(), {'closeToTray'});
        reopened.dispose();
      }
    },
  );

  test('rapid tray preference writes retain newest choice', () async {
    final c = VaultController(core: FakeCore(), platform: NoNativePlatform());
    await c.initialize();
    final preferences = DelayedWindowPreferences();
    c.preferences = preferences;
    final first = c.setCloseToTray(false);
    final last = c.setCloseToTray(true);
    expect(c.closeToTray, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(preferences.values, [false]);
    preferences.gates.first.complete(true);
    await first;
    await Future<void>.delayed(Duration.zero);
    expect(preferences.values, [false, true]);
    preferences.gates.last.complete(true);
    await last;
    expect(preferences.stored, isTrue);
    c.dispose();
  });
}
