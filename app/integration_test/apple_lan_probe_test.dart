import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rw_pass/core_bridge.dart';

// Opt-in handshake only: never authenticates, accesses files or trusts the key.
// Supply an SSH server you control on the local LAN, with the app permission
// allowed through the actual OS prompt (not a mocked socket transport).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const host = String.fromEnvironment('RW_QA_LAN_HOST');
  testWidgets('App-originated Rust SSH handshake to local network', (
    tester,
  ) async {
    final core = NativeVaultCore();
    try {
      final result =
          await core.call('sftp_probe', {
                'config': {
                  'host': host,
                  'port': 22,
                  'username': 'disposable-no-auth-probe',
                },
              })
              as Map<String, dynamic>;
      expect(result['fingerprint'], startsWith('SHA256:'));
      expect(result['trusted'], isFalse);
      // Host keys are public; no authentication secret is passed or logged.
      debugPrint(
        'RW_LAN_QA host=$host fingerprint=${result['fingerprint']} trusted=false',
      );
    } finally {
      core.dispose();
    }
  }, skip: host.isEmpty);
}
