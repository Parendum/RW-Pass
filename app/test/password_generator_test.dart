import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/password_generator.dart';

Finder key(String id) => find.byKey(ValueKey('generator-$id'));

Map<String, dynamic> generated(String password) => {
  'password': password,
  'entropy_bits': 123.456,
  'characters': password.length,
  'quality': 'Excellent',
};

class Harness {
  final requests = <Map<String, dynamic>>[],
      preferences = <Map<String, dynamic>>[];
  final copied = <String>[];
  final pending = <Completer<Map<String, dynamic>>>[];
  final result = Completer<String?>();
  bool manual = false;
  Future<Map<String, dynamic>> generate(Map<String, dynamic> options) async {
    requests.add(Map<String, dynamic>.from(options));
    if (manual) {
      final completion = Completer<Map<String, dynamic>>();
      pending.add(completion);
      return completion.future;
    }
    return generated('generated-${requests.length}');
  }
}

Future<Harness> mount(
  WidgetTester tester, {
  Size size = const Size(1200, 800),
  Map<String, dynamic> options = const {},
  Harness? harness,
  bool use = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final h = harness ?? Harness();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final result = await showDialog<String>(
                context: context,
                builder: (_) => PasswordGenerator(
                  generate: h.generate,
                  onCopy: (value) async {
                    h.copied.add(value);
                  },
                  initialOptions: options,
                  usePassword: use,
                  onOptionsChanged: h.preferences.add,
                ),
              );
              h.result.complete(result);
            },
            child: const Text('Open generator'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open generator'));
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  return h;
}

Future<void> tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

String output(WidgetTester tester) =>
    tester.widget<TextField>(key('output')).controller!.text;
bool copyEnabled(WidgetTester tester) =>
    tester.widget<IconButton>(key('copy')).onPressed != null;

void main() {
  for (final size in [
    const Size(1200, 800),
    const Size(650, 460),
    const Size(390, 667),
    const Size(320, 568),
  ]) {
    testWidgets('Generator fits $size with advanced controls and passphrase', (
      tester,
    ) async {
      await mount(tester, size: size, options: {'advanced': true});
      expect(tester.takeException(), isNull);
      expect(output(tester), 'generated-1');
      await tap(tester, key('hex'));
      expect(tester.takeException(), isNull);
      await tap(tester, key('tab-passphrase'));
      await tap(tester, key('word-case'));
      await tap(tester, find.text('Title Case').last);
      expect(tester.takeException(), isNull);
      expect(find.text('EFF large word list · 7,776 words'), findsOneWidget);
    });
  }

  testWidgets(
    'Basic symbols expand to union while advanced choices survive toggling',
    (tester) async {
      final h = await mount(
        tester,
        options: {
          'character_groups': ['uppercase', 'lowercase', 'punctuation'],
          'additional_chars': 'Ω',
          'excluded_chars': 'x',
          'exclude_similar': true,
          'ensure_each_group': true,
          'advanced': false,
          'basic_symbols': true,
          'password': 'must-not-persist',
          'unknown': 'must-not-persist',
        },
      );
      expect(
        h.requests.last['character_groups'],
        containsAll([
          'logograms',
          'punctuation',
          'quotes',
          'dashes',
          'math',
          'braces',
        ]),
      );
      expect(h.requests.last['additional_chars'], '');
      expect(h.requests.last['exclude_similar'], false);
      await tap(tester, key('advanced'));
      expect(h.requests.last['character_groups'], [
        'uppercase',
        'lowercase',
        'punctuation',
      ]);
      expect(h.requests.last['additional_chars'], 'Ω');
      expect(h.requests.last['excluded_chars'], 'x');
      expect(h.requests.last['exclude_similar'], true);
      await tap(tester, key('category-quotes'));
      await tap(tester, key('advanced'));
      await tap(tester, key('category-basic_symbols'));
      expect(h.requests.last['character_groups'], ['uppercase', 'lowercase']);
      await tap(tester, key('advanced'));
      expect(h.requests.last['character_groups'], [
        'uppercase',
        'lowercase',
        'punctuation',
        'quotes',
      ]);
      expect(h.preferences.last['basic_symbols'], false);
      expect(h.preferences.last.containsKey('password'), false);
      expect(h.preferences.last.containsKey('unknown'), false);
      expect(
        h.preferences.last.values.join(' '),
        isNot(contains('generated-')),
      );
    },
  );

  testWidgets(
    'Advanced custom/excluded controls and hexadecimal send exact pool options',
    (tester) async {
      final h = await mount(tester, options: {'advanced': true});
      await tester.enterText(key('additional'), 'Ω😀');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(h.requests.last['additional_chars'], 'Ω😀');
      await tester.enterText(key('excluded'), 'abc');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(h.requests.last['excluded_chars'], 'abc');
      await tap(
        tester,
        find.text('Ensure every character group is represented'),
      );
      expect(h.requests.last['ensure_each_group'], false);
      await tap(tester, key('hex'));
      expect(h.requests.last['character_groups'], ['uppercase', 'digits']);
      expect(h.requests.last['excluded_chars'], 'GHIJKLMNOPQRSTUVWXYZ');
      expect(h.requests.last['additional_chars'], '');
      expect(h.requests.last['exclude_similar'], false);
      final first = tester.getRect(key('category-uppercase'));
      final fifth = tester.getRect(key('category-extended_ascii'));
      final sixth = tester.getRect(key('category-punctuation'));
      expect(first.top, fifth.top);
      expect(sixth.top, greaterThan(first.top));
    },
  );

  testWidgets(
    'Slider and integer field debounce, validate and clear stale output immediately',
    (tester) async {
      final h = await mount(tester);
      final slider = tester.widget<Slider>(key('length-slider'));
      slider.onChanged!(55);
      await tester.pump();
      expect(output(tester), '');
      expect(copyEnabled(tester), false);
      expect(h.requests.length, 1);
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pumpAndSettle();
      expect(h.requests.last['length'], 55);
      await tester.enterText(key('length'), '80');
      await tester.pump(const Duration(milliseconds: 80));
      await tester.enterText(key('length'), '81');
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pumpAndSettle();
      expect(h.requests.last['length'], 81);
      expect(h.requests.length, 3);
      await tester.enterText(key('length'), '');
      await tester.pump();
      expect(output(tester), '');
      expect(copyEnabled(tester), false);
      expect(find.text('Enter a length between 1 and 999.'), findsOneWidget);
      expect(tester.widget<ElevatedButton>(key('use')).onPressed, isNull);
    },
  );

  testWidgets('Request revisions reject stale success and error results', (
    tester,
  ) async {
    final h = Harness()..manual = true;
    await mount(tester, harness: h);
    expect(h.pending.length, 1);
    await tester.enterText(key('length'), '40');
    await tester.pump(const Duration(milliseconds: 160));
    expect(h.pending.length, 2);
    h.pending[0].complete(generated('obsolete-secret'));
    await tester.pump();
    expect(output(tester), '');
    expect(copyEnabled(tester), false);
    h.pending[1].complete(generated('current-secret'));
    await tester.pumpAndSettle();
    expect(output(tester), 'current-secret');
    await tester.tap(key('regenerate'));
    await tester.pump();
    expect(output(tester), '');
    await tester.enterText(key('length'), '41');
    await tester.pump(const Duration(milliseconds: 160));
    h.pending[2].completeError(const CoreException('Obsolete failure'));
    await tester.pump();
    expect(find.text('Obsolete failure'), findsNothing);
    h.pending[3].complete(generated('latest-secret'));
    await tester.pumpAndSettle();
    expect(output(tester), 'latest-secret');
  });

  testWidgets(
    'Core validation failure clears output, copy/use and safe message is visible',
    (tester) async {
      final h = Harness()..manual = true;
      await mount(tester, harness: h);
      h.pending.first.complete(generated('first-secret'));
      await tester.pumpAndSettle();
      await tester.tap(key('regenerate'));
      await tester.pump();
      h.pending.last.completeError(
        const CoreException('Choose at least one character group.'),
      );
      await tester.pumpAndSettle();
      expect(output(tester), '');
      expect(copyEnabled(tester), false);
      expect(tester.widget<ElevatedButton>(key('use')).onPressed, isNull);
      expect(find.text('Choose at least one character group.'), findsOneWidget);
      expect(find.text('first-secret'), findsNothing);
    },
  );

  testWidgets('Copy and use return only fresh password, Close returns null', (
    tester,
  ) async {
    final h = await mount(tester);
    await tester.tap(key('copy'));
    expect(h.copied, ['generated-1']);
    await tester.tap(key('use'));
    await tester.pumpAndSettle();
    expect(await h.result.future, 'generated-1');
  });

  testWidgets(
    'Closing pending dialog discards late result without framework errors',
    (tester) async {
      final h = Harness()..manual = true;
      await mount(tester, harness: h);
      await tester.tap(key('close'));
      await tester.pumpAndSettle();
      expect(await h.result.future, isNull);
      h.pending.first.complete(generated('late-secret'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('late-secret'), findsNothing);
    },
  );

  testWidgets(
    'Passphrase controls send word count, custom separator and word case',
    (tester) async {
      final h = await mount(
        tester,
        options: {
          'mode': 'passphrase',
          'word_count': 9,
          'separator': '::',
          'word_case': 'mixed',
        },
      );
      expect(h.requests.first, {
        'mode': 'passphrase',
        'word_count': 9,
        'separator': '::',
        'word_case': 'mixed',
      });
      await tester.enterText(key('word-count'), '12');
      await tester.enterText(key('separator'), '--');
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pumpAndSettle();
      expect(h.requests.last['word_count'], 12);
      expect(h.requests.last['separator'], '--');
      await tap(tester, key('word-case'));
      await tap(tester, find.text('UPPER CASE').last);
      expect(h.requests.last['word_case'], 'upper');
      await tap(tester, key('separator-choice'));
      await tap(tester, find.text('Hyphen').last);
      expect(h.requests.last['separator'], '-');
      expect(h.preferences.last['mode'], 'passphrase');
    },
  );

  testWidgets(
    'Mobile keyboard insets retain usable scrolling and close action',
    (tester) async {
      await mount(
        tester,
        size: const Size(390, 667),
        options: {'advanced': true},
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 250);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.ensureVisible(key('excluded'));
      await tester.enterText(key('excluded'), 'xyz');
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(key('close').hitTestable(), findsOneWidget);
    },
  );
}
