import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/otp_widgets.dart';

Map<String, dynamic> code({
  String value = '123456',
  int remaining = 20,
  int period = 30,
  int? validUntil,
  Map<String, dynamic>? config,
}) => {
  'code': value,
  'remaining': remaining,
  'period': period,
  // Keep the full interval even when the first frame crosses a second boundary.
  // Tests for explicit expiry still use the supplied absolute timestamp.
  'valid_until':
      validUntil ?? DateTime.now().millisecondsSinceEpoch / 1000 + remaining,
  'digits': value.length,
  'steam': false,
  if (config != null) 'config': config,
};

const standard = <String, dynamic>{
  'secret': 'JBSWY3DPEHPK3PXP',
  'digits': 6,
  'period': 30,
  'algorithm': 'SHA1',
  'steam': false,
};

Widget live({
  Object identity = 'first',
  required OtpCodeFetcher fetch,
  Future<void> Function(String)? copy,
  bool mobile = false,
}) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: 330,
        child: OtpCodeView(
          identity: identity,
          fetchCode: fetch,
          onCopy: copy ?? (_) async {},
          mobile: mobile,
        ),
      ),
    ),
  ),
);

Future<void> setup(
  WidgetTester tester, {
  required OtpPreview preview,
  Map<String, dynamic> initial = const {},
  ValueChanged<Map<String, dynamic>?>? onResult,
  bool mobile = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final result = await showOtpSetupDialog(
                context,
                initialConfig: initial,
                preview: preview,
                mobile: mobile,
              );
              onResult?.call(result);
            },
            child: const Text('Open setup'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open setup'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('live code uses core timing and copies raw code', (tester) async {
    var calls = 0;
    String? copied;
    await tester.pumpWidget(
      live(
        mobile: true,
        fetch: () async => code(remaining: ++calls == 1 ? 20 : 9),
        copy: (value) async => copied = value,
      ),
    );
    await tester.pump();
    expect(find.text('123 456'), findsOneWidget);
    expect(find.textContaining('20 seconds'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      closeTo(20 / 30, .001),
    );
    await tester.tap(find.text('123 456'));
    await tester.pump();
    expect(copied, '123456');
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(calls, 2);
    expect(find.textContaining('9 seconds'), findsOneWidget);
    final text = tester.widget<Text>(find.text('123 456'));
    expect(
      text.style?.color,
      Theme.of(tester.element(find.text('123 456'))).colorScheme.error,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'slow refresh never overlaps and identity discards stale results',
    (tester) async {
      final oldRequest = Completer<Map<String, dynamic>>();
      final newRequest = Completer<Map<String, dynamic>>();
      var oldCalls = 0;
      var newCalls = 0;
      await tester.pumpWidget(
        live(
          fetch: () {
            oldCalls++;
            return oldRequest.future;
          },
        ),
      );
      await tester.pump(const Duration(seconds: 3));
      expect(oldCalls, 1);
      await tester.pumpWidget(
        live(
          identity: 'second',
          fetch: () {
            newCalls++;
            return newRequest.future;
          },
        ),
      );
      expect(find.text('123 456'), findsNothing);
      expect(
        newCalls,
        1,
      ); // An abandoned old-entry request cannot block this one.
      newRequest.complete(code(value: '222222'));
      await tester.pump();
      await tester.pump();
      expect(find.text('222 222'), findsOneWidget);
      oldRequest.complete(code(value: '111111'));
      await tester.pump();
      expect(find.text('111 111'), findsNothing);
      expect(find.text('222 222'), findsOneWidget);
      expect(newCalls, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'entry change clears visible code before next request completes',
    (tester) async {
      await tester.pumpWidget(live(fetch: () async => code()));
      await tester.pump();
      expect(find.text('123 456'), findsOneWidget);
      final pending = Completer<Map<String, dynamic>>();
      await tester.pumpWidget(
        live(identity: 'new-session', fetch: () => pending.future),
      );
      expect(find.text('123 456'), findsNothing);
      expect(find.text('Refreshing code…'), findsOneWidget);
      pending.completeError(StateError('old sensitive error'));
      await tester.pump();
      expect(find.text('Code unavailable. Try again.'), findsOneWidget);
      expect(find.textContaining('sensitive'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('expired and failed code clears and recovers on later tick', (
    tester,
  ) async {
    var calls = 0;
    var copies = 0;
    await tester.pumpWidget(
      live(
        fetch: () async {
          calls++;
          if (calls == 1) return code(validUntil: 1);
          if (calls == 2) throw StateError('secret must not be shown');
          return code(value: 'ABC2D');
        },
        copy: (_) async => copies++,
      ),
    );
    await tester.pump();
    expect(find.text('123 456'), findsNothing);
    expect(copies, 0);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Code unavailable. Try again.'), findsOneWidget);
    expect(find.textContaining('secret must'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('ABC2D'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('expiry clears visible code while refresh is still pending', (
    tester,
  ) async {
    final pending = Completer<Map<String, dynamic>>();
    var calls = 0;
    await tester.pumpWidget(
      live(
        fetch: () {
          calls++;
          return calls == 1
              ? Future.value(
                  code(
                    validUntil:
                        DateTime.now().millisecondsSinceEpoch ~/ 1000 + 1,
                  ),
                )
              : pending.future;
        },
      ),
    );
    await tester.pump();
    expect(find.text('123 456'), findsOneWidget);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('123 456'), findsNothing);
    expect(find.text('Refreshing code…'), findsOneWidget);
    pending.complete(code(value: '987654'));
    await tester.pump();
    await tester.pump();
    expect(find.text('987 654'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('countdown keeps moving while core refresh is pending', (
    tester,
  ) async {
    final pending = Completer<Map<String, dynamic>>();
    var calls = 0;
    await tester.pumpWidget(
      live(fetch: () => ++calls == 1 ? Future.value(code()) : pending.future),
    );
    await tester.pump();
    final previous = tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
        .value!;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(calls, 2);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      lessThan(previous),
    );
    expect(find.text('123 456'), findsOneWidget);
    pending.complete(code());
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'inactive app hides code, stops polling and fetches fresh on resume',
    (tester) async {
      var calls = 0;
      final fresh = Completer<Map<String, dynamic>>();
      await tester.pumpWidget(
        live(fetch: () => ++calls == 1 ? Future.value(code()) : fresh.future),
      );
      await tester.pump();
      expect(find.text('123 456'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text('123 456'), findsNothing);
      expect(find.text('Code hidden while app is inactive.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(calls, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(calls, 2);
      expect(find.text('123 456'), findsNothing);
      fresh.complete(code(value: '654321'));
      await tester.pump();
      await tester.pump();
      expect(find.text('654 321'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('resume request ignores completion from before suspension', (
    tester,
  ) async {
    final old = Completer<Map<String, dynamic>>();
    var calls = 0;
    await tester.pumpWidget(
      live(
        fetch: () =>
            ++calls == 1 ? old.future : Future.value(code(value: '654321')),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
    expect(find.text('654 321'), findsOneWidget);
    old.complete(code(value: '111111'));
    await tester.pump();
    expect(find.text('111 111'), findsNothing);
    expect(find.text('654 321'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('dispose ignores pending fetch and stops polling', (
    tester,
  ) async {
    final pending = Completer<Map<String, dynamic>>();
    var calls = 0;
    await tester.pumpWidget(
      live(
        fetch: () {
          calls++;
          return pending.future;
        },
      ),
    );
    await tester.pumpWidget(const SizedBox());
    pending.complete(code());
    await tester.pump(const Duration(seconds: 5));
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('stale copy failure cannot affect new identity', (tester) async {
    final pendingCopy = Completer<void>();
    await tester.pumpWidget(
      live(fetch: () async => code(), copy: (_) => pendingCopy.future),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Copy one-time password'));
    await tester.pumpWidget(
      live(
        identity: 'second',
        fetch: () async => code(value: '654321'),
      ),
    );
    await tester.pump();
    pendingCopy.completeError(StateError('stale'));
    await tester.pump();
    expect(find.text('654 321'), findsOneWidget);
    expect(find.textContaining('Could not copy'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('setup hides key and validates seed without invoking core', (
    tester,
  ) async {
    var calls = 0;
    await setup(
      tester,
      preview: (config) async {
        calls++;
        return code(config: config);
      },
    );
    expect(
      tester.widget<TextField>(find.byType(TextField).first).obscureText,
      isTrue,
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a secret key or setup URI.'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, '123 not base32');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      find.text('Use a Base32 key (letters A–Z and digits 2–7).'),
      findsOneWidget,
    );
    expect(calls, 0);
    await tester.tap(find.byTooltip('Show secret key'));
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField).first).obscureText,
      isFalse,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('pasted URI preview applies normalized parameters before save', (
    tester,
  ) async {
    const uri =
        'otpauth://totp/Account?secret=JBSWY3DPEHPK3PXP&digits=8&period=60&algorithm=SHA256';
    final normalized = {
      ...standard,
      'digits': 8,
      'period': 60,
      'algorithm': 'SHA256',
    };
    final requests = <Map<String, dynamic>>[];
    Map<String, dynamic>? saved;
    await setup(
      tester,
      preview: (config) async {
        requests.add(Map<String, dynamic>.from(config));
        return code(value: '12345678', period: 60, config: normalized);
      },
      onResult: (value) => saved = value,
    );
    await tester.enterText(find.byType(TextFormField).first, uri);
    await tester.tap(find.text('Preview code'));
    await tester.pumpAndSettle();
    expect(requests.single['secret'], uri);
    expect(find.text('1234 5678'), findsOneWidget);
    expect(find.text('Custom'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, normalized);
    expect(requests.last['digits'], 8);
    expect(requests.last['period'], 60);
    expect(requests.last['algorithm'], 'SHA256');
  });

  testWidgets('custom period enforces 1 through 86400 seconds', (tester) async {
    var calls = 0;
    await setup(
      tester,
      initial: {...standard, 'period': 60},
      preview: (config) async {
        calls++;
        return code(config: config);
      },
    );
    final period = find.widgetWithText(TextFormField, 'Period (seconds)');
    await tester.enterText(period, '0');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      find.text('Enter a period from 1 to 86400 seconds.'),
      findsOneWidget,
    );
    await tester.enterText(period, '86401');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    await tester.enterText(period, '86400');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.byType(OtpSetupDialog), findsNothing);
  });

  testWidgets(
    'editing during preview discards old result and errors stay generic',
    (tester) async {
      final pending = Completer<Map<String, dynamic>>();
      await setup(tester, initial: standard, preview: (_) => pending.future);
      await tester.tap(find.text('Preview code'));
      await tester.pump();
      await tester.enterText(find.byType(TextFormField).first, 'MYNEWSECRET');
      pending.complete(code(config: standard));
      await tester.pump();
      expect(find.text('123 456'), findsNothing);
      expect(
        tester
            .widget<TextFormField>(find.byType(TextFormField).first)
            .controller
            ?.text,
        'MYNEWSECRET',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('setup preview clears when its core deadline expires', (
    tester,
  ) async {
    await setup(
      tester,
      initial: standard,
      preview: (config) async => code(
        validUntil: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 1,
        config: config,
      ),
    );
    await tester.tap(find.text('Preview code'));
    await tester.pumpAndSettle();
    expect(find.text('123 456'), findsOneWidget);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('123 456'), findsNothing);
    expect(find.text('Preview expired. Generate a new code.'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('saving imported Steam configuration preserves its period', (
    tester,
  ) async {
    final imported = {...standard, 'steam': true, 'digits': 5, 'period': 45};
    Map<String, dynamic>? requested;
    Map<String, dynamic>? saved;
    await setup(
      tester,
      initial: imported,
      preview: (config) async {
        requested = Map<String, dynamic>.from(config);
        return code(value: 'ABC2D', period: 45, config: config);
      },
      onResult: (result) => saved = result,
    );
    expect(find.text('Steam'), findsOneWidget);
    expect(
      find.text('Steam Guard · 5 characters · 45 seconds'),
      findsOneWidget,
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(requested, imported);
    expect(saved, imported);
  });

  testWidgets('edited seed starts new preview while old call stalls', (
    tester,
  ) async {
    final old = Completer<Map<String, dynamic>>();
    final current = Completer<Map<String, dynamic>>();
    final requestMaps = <Map<String, dynamic>>[];
    await setup(
      tester,
      initial: standard,
      preview: (config) {
        requestMaps.add(config);
        return requestMaps.length == 1 ? old.future : current.future;
      },
    );
    await tester.tap(find.text('Preview code'));
    await tester.pump();
    await tester.enterText(find.byType(TextFormField).first, 'MYNEWSECRET');
    await tester.pump();
    await tester.tap(find.text('Preview code'));
    await tester.pump();
    expect(requestMaps.length, 2);
    old.completeError(StateError('obsolete secret'));
    await tester.pump();
    expect(requestMaps.first, isEmpty);
    expect(find.text('Generating preview…'), findsOneWidget);
    expect(find.textContaining('Could not generate'), findsNothing);
    current.complete(
      code(value: '654321', config: {...standard, 'secret': 'MYNEWSECRET'}),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('654 321'), findsOneWidget);
    expect(requestMaps.last, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('setup disposal ignores late preview failure', (tester) async {
    final pending = Completer<Map<String, dynamic>>();
    await setup(tester, initial: standard, preview: (_) => pending.future);
    await tester.tap(find.text('Preview code'));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    pending.completeError(StateError('secret'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('secret'), findsNothing);
  });

  testWidgets('mobile setup remains usable with keyboard and long URI', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await setup(
      tester,
      mobile: true,
      initial: {...standard, 'period': 60},
      preview: (config) async => code(config: config),
    );
    await tester.enterText(
      find.byType(TextFormField).first,
      'otpauth://totp/${'VeryLongAccount' * 30}?secret=JBSWY3DPEHPK3PXP',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(OtpSetupDialog), findsNothing);
  });
}
