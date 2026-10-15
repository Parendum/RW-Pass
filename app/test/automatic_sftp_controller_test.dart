import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/core_bridge.dart';
import 'package:rw_pass/platform_service.dart';
import 'package:rw_pass/vault_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

const path = '/cache/automatic.kdbx';
const config = <String, dynamic>{
  'host': 'sftp.invalid',
  'port': 22,
  'username': 'alice',
  'remote_path': '/vault.kdbx',
  'host_key_sha256': 'SHA256:trusted',
  'auth_method': 'password',
  'password': 'SESSION_ONLY',
};
Map<String, dynamic> data({String location = path, String name = 'Local'}) => {
  'path': location,
  'name': name,
  'entries': <dynamic>[],
  'groups': <dynamic>[],
  'dirty': false,
};

class AutoCore implements VaultCore {
  final calls = <(String, Map<String, dynamic>)>[];
  Map<String, dynamic> current = data();
  Completer<dynamic>? response;
  Completer<void>? editGate;
  bool failSync = false;
  bool failSave = false;
  bool unlocked = false;
  int count(String op) => calls.where((call) => call.$1 == op).length;
  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    calls.add((op, jsonDecode(jsonEncode(args)) as Map<String, dynamic>));
    switch (op) {
      case 'open':
      case 'create':
        unlocked = true;
        return current = data(location: args['path'] as String);
      case 'edit':
        await editGate?.future;
        return current;
      case 'save':
        if (failSave) throw const CoreException('Local save failed');
        return current;
      case 'save_as':
        return current = data(location: args['path'] as String);
      case 'sync':
        if (failSync) {
          throw const CoreException(
            'Both copies changed; keep both',
            'conflict',
          );
        }
        if (response != null) return response!.future;
        current = data(name: 'Newer remote');
        return {'state': 'downloaded', 'vault': current};
      case 'list':
        return current;
      case 'status':
        return {'unlocked': unlocked, 'dirty': false};
      case 'lock':
        unlocked = false;
    }
    return null;
  }

  @override
  void dispose() {}
}

class AutoPlatform extends PlatformService {
  int reads = 0;
  @override
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? args]) async {
    dynamic result;
    if (method == 'biometricStatus') result = {'available': true};
    if (method == 'autofillStatus') result = {'available': false};
    if (method == 'hasUnlockSecret') result = true;
    if (method == 'readUnlockSecret') {
      reads++;
      result = 'MASTER_SESSION_ONLY';
    }
    return result as T?;
  }
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 35));
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AutoCore core;
  late AutoPlatform platform;
  late VaultController c;
  var disposed = false;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    core = AutoCore();
    platform = AutoPlatform();
    c = VaultController(
      core: core,
      platform: platform,
      automaticSyncDelay: const Duration(milliseconds: 10),
    );
    await c.initialize();
    c.configureSftp(config, cachePath: path);
    disposed = false;
  });
  tearDown(() {
    if (!disposed) c.dispose();
  });
  test(
    'password unlock returns before one remote check and accepts download',
    () async {
      expect(await c.unlock(path, 'master'), isTrue);
      expect(c.vault!.name, 'Local');
      expect(core.count('sync'), 0);
      await settle();
      expect(core.count('sync'), 1);
      expect(c.vault!.name, 'Newer remote');
      expect(c.syncState, 'Updated from SFTP');
      await settle();
      expect(core.count('sync'), 1);
    },
  );
  test(
    'verified upload cleanup warning remains visible without failing sync',
    () async {
      c.syncOnUnlock = false;
      await c.unlock(path, 'master');
      core.response = Completer<dynamic>();
      final result = c.synchronize();
      await settle();
      core.response!.complete({
        'state': 'uploaded',
        'vault': data(),
        'backup_warning':
            'Database uploaded and verified. Older backups could not be cleaned up.',
      });
      expect(await result, isTrue);
      expect(c.syncState, 'Changes sent to SFTP');
      expect(c.syncNotice, contains('Older backups'));
      expect(c.error, isNull);
      expect(c.vault, isNotNull);
    },
  );
  test('biometric unlock authenticates then queues one check', () async {
    c.lastPath = path;
    expect(await c.biometricUnlock(), isTrue);
    expect(platform.reads, 1);
    expect(core.count('sync'), 0);
    await settle();
    expect(core.count('sync'), 1);
  });
  test('create and unbound local vaults never automatically sync', () async {
    await c.unlock(path, 'master', create: true);
    await settle();
    expect(core.count('sync'), 0);
    await c.unlock('/local.kdbx', 'master');
    await c.mutate('edit', {});
    await settle();
    expect(core.count('sync'), 0);
  });
  test('successful local saves and browser notifications debounce', () async {
    c.syncOnUnlock = false;
    await c.unlock(path, 'master');
    expect(await c.mutate('edit', {}), isTrue);
    expect(await c.mutate('edit', {}), isTrue);
    c.notifyLocalSave(session: c.sessionRevision, path: path);
    expect(core.count('sync'), 0);
    await settle();
    expect(core.count('sync'), 1);
    expect(core.count('save'), 3);
  });
  test(
    'sync failure keeps unlock and saved changes successful without spinning retries',
    () async {
      core.failSync = true;
      expect(await c.unlock(path, 'master'), isTrue);
      await settle();
      expect(c.vault, isNotNull);
      expect(c.error, isNull);
      expect(c.syncNotice, contains('Both copies changed'));
      await settle();
      expect(core.count('sync'), 1);
      expect(await c.mutate('edit', {}), isTrue);
      await settle();
      expect(core.count('sync'), 2);
      expect(c.syncNotice, startsWith('Changes saved locally.'));
      expect(c.error, isNull);
    },
  );
  test('failed local saves never trigger sync', () async {
    c.syncOnUnlock = false;
    await c.unlock(path, 'master');
    core.failSave = true;
    expect(await c.mutate('edit', {}), isFalse);
    await settle();
    expect(core.count('sync'), 0);
    expect(c.error, 'Local save failed');
  });
  test('automatic sync preserves an existing foreground warning', () async {
    await c.unlock(path, 'master');
    c.error = 'Fingerprint setup warning';
    await settle();
    expect(c.error, 'Fingerprint setup warning');
  });
  test(
    'preferences default enabled and disabled values persist without secrets',
    () async {
      expect(c.syncOnUnlock, isTrue);
      expect(c.syncAfterSave, isTrue);
      c.syncOnUnlock = false;
      c.syncAfterSave = false;
      await c.saveSettings();
      await c.unlock(path, 'master');
      await c.mutate('edit', {});
      await settle();
      expect(core.count('sync'), 0);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('syncOnUnlock'), isFalse);
      expect(prefs.getBool('syncAfterSave'), isFalse);
      expect(prefs.getString('sftp'), isNot(contains('SESSION_ONLY')));
      final restored = VaultController(core: AutoCore(), platform: platform);
      await restored.initialize();
      expect(restored.syncOnUnlock, isFalse);
      expect(restored.syncAfterSave, isFalse);
      restored.dispose();
    },
  );
  test(
    'manual check consumes queued work and joins an in-flight sync',
    () async {
      await c.unlock(path, 'master');
      core.response = Completer<dynamic>();
      final first = c.synchronize();
      await Future<void>.delayed(Duration.zero);
      expect(core.count('sync'), 1);
      c.notifyLocalSave(session: c.sessionRevision, path: path);
      final duplicate = c.synchronize();
      await settle();
      expect(core.count('sync'), 1);
      core.response!.complete({'state': 'unchanged', 'vault': core.current});
      expect(await first, isTrue);
      expect(await duplicate, isTrue);
      await settle();
      expect(core.count('sync'), 1);
    },
  );
  test('pending check waits for ordinary core action to finish', () async {
    await c.unlock(path, 'master');
    core.editGate = Completer<void>();
    final edit = c.mutate('edit', {});
    await settle();
    expect(c.busy, isTrue);
    expect(core.count('sync'), 0);
    core.editGate!.complete();
    expect(await edit, isTrue);
    await settle();
    expect(core.count('sync'), 1);
  });
  for (final change in ['lock', 'dispose', 'path', 'config', 'copy']) {
    test('$change cancels queued automatic work', () async {
      await c.unlock(path, 'master');
      switch (change) {
        case 'lock':
          await c.lock();
        case 'dispose':
          c.dispose();
          disposed = true;
        case 'path':
          c.lastPath = '/elsewhere.kdbx';
        case 'config':
          c.configureSftp({...config, 'host': 'other.invalid'});
        case 'copy':
          await c.saveCopy('/copy.kdbx');
      }
      await settle();
      expect(core.count('sync'), 0);
      expect(c.syncNotice, isNull);
    });
  }
  for (final change in ['lock', 'dispose', 'path', 'direct_config']) {
    test('$change rejects an in-flight result', () async {
      await c.unlock(path, 'master');
      core.response = Completer<dynamic>();
      final operation = c.synchronize();
      await Future<void>.delayed(Duration.zero);
      expect(core.count('sync'), 1);
      switch (change) {
        case 'lock':
          await c.lock();
        case 'dispose':
          c.dispose();
          disposed = true;
        case 'path':
          c.lastPath = '/elsewhere.kdbx';
        case 'direct_config':
          c.sftp['username'] = 'bob';
      }
      core.response!.complete({
        'state': 'downloaded',
        'vault': data(name: 'Stale remote'),
      });
      await operation;
      expect(c.vault?.name, isNot('Stale remote'));
      expect(c.syncNotice, isNull);
      expect(c.error, isNull);
    });
  }
  test(
    'connection configuration cannot change during an active sync',
    () async {
      await c.unlock(path, 'master');
      core.response = Completer<dynamic>();
      final operation = c.synchronize();
      await Future<void>.delayed(Duration.zero);
      expect(
        () => c.configureSftp({...config, 'host': 'other.invalid'}),
        throwsStateError,
      );
      expect(c.sftp['host'], config['host']);
      core.response!.complete({'state': 'unchanged', 'vault': core.current});
      expect(await operation, isTrue);
    },
  );
  test(
    'late sync failure from a changed binding shields the old core session',
    () async {
      await c.unlock(path, 'master');
      core.response = Completer<dynamic>();
      final operation = c.synchronize();
      await Future<void>.delayed(Duration.zero);
      c.sftp['remote_path'] = '/changed.kdbx';
      core.response!.completeError(const CoreException('Old endpoint failed'));
      await operation;
      expect(c.vault, isNull);
      expect(core.count('lock'), 1);
      expect(c.error, isNull);
      expect(c.syncNotice, isNull);
    },
  );

  test('late result cannot lock a newer unlocked session', () async {
    await c.unlock(path, 'master');
    core.response = Completer<dynamic>();
    final operation = c.synchronize();
    await Future<void>.delayed(Duration.zero);
    await c.lock();
    c.syncOnUnlock = false;
    expect(await c.unlock('/new-session.kdbx', 'master'), isTrue);
    core.response!.complete({
      'state': 'downloaded',
      'vault': data(name: 'Old remote'),
    });
    await operation;
    expect(c.vault!.path, '/new-session.kdbx');
    expect(core.count('lock'), 1);
  });

  for (final missing in ['password', 'host_key_sha256']) {
    test('missing $missing skips network and requests setup', () async {
      c.configureSftp({...config}..remove(missing), cachePath: path);
      expect(await c.unlock(path, 'master'), isTrue);
      await settle();
      expect(core.count('sync'), 0);
      expect(c.syncNotice, contains('Settings → Sync'));
      expect(c.vault, isNotNull);
      expect(c.error, isNull);
    });
  }
  test('managed keys automatically sync without saving credentials', () async {
    final dir = await Directory.systemTemp.createTemp('rw-auto-sync-');
    c.dispose();
    c = VaultController(
      core: core,
      platform: platform,
      applicationSupportDirectory: () async => dir,
      automaticSyncDelay: const Duration(milliseconds: 10),
    );
    await c.initialize();
    c.configureSftp({...config, 'auth_method': 'managed_key'}, cachePath: path);
    await c.saveSettings();
    await c.unlock(path, 'master');
    await settle();
    expect(core.count('sync'), 1);
    final sent = core.calls.singleWhere((call) => call.$1 == 'sync').$2;
    expect(sent['config']['managed_key_directory'], endsWith('/ssh'));
    expect(sent['config'].containsKey('password'), isFalse);
    final saved = (await SharedPreferences.getInstance()).getString('sftp')!;
    expect(saved, isNot(contains('managed_key_directory')));
    expect(saved, isNot(contains('SESSION_ONLY')));
    await dir.delete(recursive: true);
  });
}
