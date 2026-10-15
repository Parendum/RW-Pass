import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rw_pass/platform_service.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Missing Linux key is detected before fingerprint authentication',
    (tester) async {
      final directory = await Directory.systemTemp.createTemp(
        'rw-pass-no-key-',
      );
      final args = {'vaultId': '${directory.path}/never-stored.kdbx'};
      try {
        expect(
          await PlatformService.channel.invokeMethod('hasUnlockSecret', args),
          isFalse,
        );
        await expectLater(
          PlatformService.channel.invokeMethod('readUnlockSecret', {
            ...args,
            'allowWeak': true,
          }),
          throwsA(
            isA<PlatformException>()
                .having((error) => error.code, 'code', 'unlock_key_missing')
                .having(
                  (error) => error.message,
                  'message',
                  contains('No saved unlock key'),
                ),
          ),
        );
        await expectLater(
          PlatformService.channel.invokeMethod('readUnlockSecret', {
            ...args,
            'allowWeak': false,
          }),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'weaker_unlock_disabled',
            ),
          ),
        );
        expect(
          await PlatformService.channel.invokeMethod('hasUnlockSecret', args),
          isFalse,
        );
      } finally {
        await directory.delete();
      }
    },
    skip: !Platform.isLinux,
    timeout: const Timeout(Duration(seconds: 20)),
  );
}
