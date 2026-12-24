import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/browser_extension.dart';
import 'package:rw_pass/mac_file_access.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop_scale_test.dart' show NoNativePlatform;
import 'widget_test.dart' show FakeCore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('rw_pass/desktop');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const vault = '/example/test.kdbx';
  const key = '/example/test.keyx';
  final requests = <MethodCall>[];

  setUp(() {
    requests.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      requests.add(call);
      return false;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    MacFileAccess.sandboxed = false;
  });

  test('direct builds need no extra file permissions', () async {
    expect(await MacFileAccess.authorize(vault, folder: true), isTrue);
    expect(await MacFileAccess.authorize(key), isTrue);
    expect(requests, isEmpty);
  });

  test(
    'sandbox honors cancellation and scopes keys to individual files',
    () async {
      MacFileAccess.sandboxed = true;
      expect(await MacFileAccess.authorize(vault, folder: true), isFalse);
      expect(await MacFileAccess.authorize(key), isFalse);
      expect(requests.map((call) => call.method), [
        'authorizeFile',
        'authorizeFile',
      ]);
      expect(requests.map((call) => call.arguments), [
        {'path': vault, 'folder': true},
        {'path': key, 'folder': false},
      ]);
    },
  );

  test(
    'Mac App Store initializes Safari without enabling browser access',
    () async {
      MacFileAccess.sandboxed = true;
      SharedPreferences.setMockInitialValues({
        'browserExtension': BrowserExtension.rwPass.id,
        'sftp':
            '{"auth_method":"private_key","private_key_path":"/example/test.keyx"}',
      });
      final c = VaultController(core: FakeCore(), platform: NoNativePlatform());
      addTearDown(c.dispose);
      await c.initialize();
      expect(c.browserEnabled, isFalse);
      expect(c.browserExtension, BrowserExtension.keepassxc);
      expect(requests.single.arguments, {'path': key, 'folder': false});
    },
  );
}
