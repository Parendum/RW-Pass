import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/sftp_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'settings_navigation_test.dart' show openSettings, chooseTab;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const desktop = MethodChannel('rw_pass/desktop');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(desktop, (_) async => true);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(desktop, null);
  });
  test(
    'Retention survives every authentication mode without storing secrets',
    () {
      for (final method in SftpAuthMethod.values) {
        final saved = sftpConfiguration({
          'auth_method': method.id,
          'backup_count': 23,
          'password': 'secret',
          'private_key_passphrase': 'secret',
        }, includeSecrets: false);
        expect(saved['backup_count'], 23);
        expect(saved.containsKey('password'), isFalse);
        expect(saved.containsKey('private_key_passphrase'), isFalse);
      }
    },
  );
  for (final width in [320.0, 1200.0]) {
    testWidgets('Backup count defaults to ten and persists at $width', (
      tester,
    ) async {
      final c = await openSettings(tester, size: Size(width, 844));
      await chooseTab(tester, 'Sync');
      final field = find.byKey(const ValueKey('sftp-backup-count'));
      await tester.scrollUntilVisible(
        field,
        200,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('sftp-settings-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, '10');
      await tester.enterText(field, '3');
      await tester.tap(find.text('Save settings'));
      await tester.pumpAndSettle();
      expect(c.sftp['backup_count'], 3);
      final prefs = await SharedPreferences.getInstance();
      expect((jsonDecode(prefs.getString('sftp')!) as Map)['backup_count'], 3);
      // Saving retention is metadata-only, not an immediate cleanup or sync.
      expect(c.syncNotice, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('Invalid limits stay in settings; zero explicitly keeps all', (
    tester,
  ) async {
    final c = await openSettings(tester, size: const Size(1200, 844));
    await chooseTab(tester, 'Sync');
    final field = find.byKey(const ValueKey('sftp-backup-count'));
    await tester.scrollUntilVisible(
      field,
      200,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('sftp-settings-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    for (final invalid in ['', '-1', '1001', '1.5', 'abc']) {
      await tester.enterText(field, invalid);
      await tester.tap(find.text('Save settings'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Enter a backup limit'), findsOneWidget);
      expect(c.sftp.containsKey('backup_count'), isFalse);
    }
    await tester.enterText(field, '0');
    await tester.tap(find.text('Save settings'));
    await tester.pumpAndSettle();
    expect(c.sftp['backup_count'], 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
