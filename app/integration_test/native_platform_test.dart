import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('wang.ruiz.rw_pass/platform');
  testWidgets(
    'Native provider status and absent-biometric fail-closed storage',
    (tester) async {
      debugPrint('Checking biometric status');
      final bio = await channel.invokeMapMethod<String, dynamic>(
        'biometricStatus',
      );
      expect(bio?['available'], isA<bool>());
      expect(bio?['weak'], Platform.isLinux || Platform.isWindows);
      debugPrint('Biometric status: $bio');
      debugPrint('Checking autofill status');
      final autofill = await channel.invokeMapMethod<String, dynamic>(
        'autofillStatus',
      );
      debugPrint('Autofill status: $autofill');
      expect(autofill?['available'], Platform.isAndroid || Platform.isIOS);
      expect(autofill?['enabled'], isA<bool>());
      if (Platform.isLinux || Platform.isWindows) {
        await expectLater(
          channel.invokeMethod('readUnlockSecret', {
            'vaultId': 'native-denial-test',
            'allowWeak': false,
          }),
          throwsA(isA<PlatformException>()),
        );
      } else if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
        const id = 'disposable-native-denial-test';
        try {
          await channel.invokeMethod('deleteUnlockSecret', {'vaultId': id});
        } on PlatformException {
          /* Provisioning errors must also fail closed. */
        }
        if (bio?['available'] == false) {
          await expectLater(
            channel.invokeMethod('storeUnlockSecret', {
              'vaultId': id,
              'secret': 'disposable-test-only',
              'allowWeak': false,
            }),
            throwsA(isA<PlatformException>()),
          );
          try {
            expect(
              await channel.invokeMethod('readUnlockSecret', {
                'vaultId': id,
                'allowWeak': false,
              }),
              isNull,
            );
          } on PlatformException {
            /* Missing signed Keychain access is a secure denial. */
          }
        }
        try {
          expect(await channel.invokeMethod('clearAutofill'), isA<bool>());
        } on PlatformException {
          /* Signing/provisioning denial must fail closed. */
        }
        if (Platform.isMacOS) {
          final directory = Directory(
            '${Platform.environment['HOME']}/.rw-pass/runtime',
          );
          await directory.create(recursive: true);
          final file = File('${directory.path}/native-integration-write-test');
          await file.writeAsString('disposable-test-only');
          expect(await file.readAsString(), 'disposable-test-only');
          await file.delete();
          final socketPath = '${directory.path}/native-integration-socket';
          final socket = await ServerSocket.bind(
            InternetAddress(socketPath, type: InternetAddressType.unix),
            0,
          );
          await socket.close();
          if (await File(socketPath).exists()) await File(socketPath).delete();
        }
        if (Platform.isAndroid) {
          expect(await channel.invokeMethod('configureAutofill'), isTrue);
        }
      }
    },
  );
}
