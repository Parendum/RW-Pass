import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Rust resolves symlinks before returning the vault path. Use the same
// spelling for the original unlock request and its saved key.
Future<Directory> vaultDocumentsDirectory() async {
  final directory = await getApplicationDocumentsDirectory();
  if (!Platform.isIOS) return directory;
  return Directory(await directory.resolveSymbolicLinks());
}

// iOS may relocate the data container on update. Only rebase files created
// directly in our Documents directory, never an arbitrary external path.
final _document = RegExp(
  r'^/(?:private/)?var/mobile/Containers/Data/Application/[0-9A-Fa-f-]{36}/Documents/([^/]+)$',
);

Future<void> restoreIosVaultPaths(
  SharedPreferences prefs,
  Directory documents, {
  required Future<bool?> Function(String) hasSavedKey,
}) async {
  String? relocated(String? old) {
    if (old == null) return null;
    final file = _document.firstMatch(old)?.group(1);
    if (file == null || file == '.' || file == '..') return null;
    return '${documents.path}/$file';
  }

  for (final key in ['lastPath', 'autofillVault', 'sftpVaultPath']) {
    final old = prefs.getString(key);
    final path = relocated(old);
    if (old == null || path == null || old == path || !path.endsWith('.kdbx')) {
      continue;
    }
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      continue;
    }

    // Keychain accounts are named after the path at enrollment. Keep that
    // identifier across upgrades without reading or rewriting the secret.
    var id = prefs.getString('iosUnlockId:$old') ?? old;
    if (relocated(id) != path) continue;
    // Earlier imports could store the key before Rust resolved /var to
    // /private/var. Only try that exact alias after a confirmed miss.
    if (id.startsWith('/private/var/') && await hasSavedKey(id) == false) {
      final alias = id.substring('/private'.length);
      if (await hasSavedKey(alias) == true) id = alias;
    }
    await prefs.setString('iosUnlockId:$path', id);
    final keyFile = prefs.getString('keyFile:$old');
    if (keyFile != null) {
      await prefs.setString('keyFile:$path', relocated(keyFile) ?? keyFile);
    }
    await prefs.setString(key, path);
  }
}
