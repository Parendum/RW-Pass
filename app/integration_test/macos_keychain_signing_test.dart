import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('RW_PASS_TEST_PROTECTED_KEYCHAIN');
  const channel = MethodChannel('wang.ruiz.rw_pass/platform');

  for (final (caseName, secret) in const [
    ('nonempty', 'disposable-keychain-signing-test-only'),
    ('empty', ''),
  ]) {
    testWidgets(
      'Signed macOS app creates, checks and deletes a protected Keychain item ($caseName secret)',
      (_) async {
        final vaultId =
            'disposable-macos-keychain-signing-'
            '${DateTime.now().microsecondsSinceEpoch}-'
            '${Random.secure().nextInt(1 << 32)}';
        final scopedArguments = <String, dynamic>{'vaultId': vaultId};

        // Exercise the production bridge and its existing biometric protections.
        // This verifies creation, metadata and deletion; it does not authenticate
        // a Touch ID scan, read a protected secret or test scan cancellation.
        try {
          final status = await channel.invokeMapMethod<String, dynamic>(
            'biometricStatus',
          );
          expect(
            status?['available'],
            isTrue,
            reason: 'This opt-in test requires available, enrolled biometrics.',
          );
          expect(status?['weak'], isFalse);
          expect(
            await channel.invokeMethod<bool>(
              'hasUnlockSecret',
              scopedArguments,
            ),
            isFalse,
            reason: '$caseName secret item must be absent before creation.',
          );
          expect(
            await channel.invokeMethod<bool>('storeUnlockSecret', {
              ...scopedArguments,
              'secret': secret,
              'allowWeak': false,
            }),
            isTrue,
            reason:
                '$caseName secret item must be created with its protection.',
          );
          expect(
            await channel.invokeMethod<bool>(
              'hasUnlockSecret',
              scopedArguments,
            ),
            isTrue,
            reason:
                '$caseName secret item must be reported present after storage.',
          );
          expect(
            await channel.invokeMethod<bool>(
              'deleteUnlockSecret',
              scopedArguments,
            ),
            isTrue,
            reason: '$caseName secret item must be deleted successfully.',
          );
          expect(
            await channel.invokeMethod<bool>(
              'hasUnlockSecret',
              scopedArguments,
            ),
            isFalse,
            reason: '$caseName secret item must be absent after deletion.',
          );
        } finally {
          // Always attempt cleanup of only this run's disposable item, including
          // when signing, biometric availability or another assertion fails.
          expect(
            await channel.invokeMethod<bool>(
              'deleteUnlockSecret',
              scopedArguments,
            ),
            isTrue,
            reason: '$caseName secret item cleanup must succeed.',
          );
        }
      },
      skip: !Platform.isMacOS || !enabled,
    );
  }
}
