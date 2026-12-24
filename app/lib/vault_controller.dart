import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'core_bridge.dart';
import 'entry_columns.dart';
import 'models.dart';
import 'mac_file_access.dart';
import 'ios_vault_paths.dart';
import 'platform_service.dart';
import 'sftp_auth.dart';
import 'browser_extension.dart';

class VaultController extends ChangeNotifier {
  VaultController({
    required this.core,
    PlatformService? platform,
    this.biometricTimeout = const Duration(seconds: 45),
    this.nativeMetadataTimeout = const Duration(seconds: 5),
    this.sftpKeyTimeout = const Duration(seconds: 15),
    this.automaticSyncDelay = const Duration(milliseconds: 500),
    Future<Directory> Function()? applicationSupportDirectory,
  }) : platform = platform ?? PlatformService(),
       _applicationSupportDirectory =
           applicationSupportDirectory ?? getApplicationSupportDirectory;
  final VaultCore core;
  final PlatformService platform;
  final Duration biometricTimeout;
  final Duration nativeMetadataTimeout;
  final Duration sftpKeyTimeout;
  final Duration automaticSyncDelay;
  final Future<Directory> Function() _applicationSupportDirectory;
  Vault? vault;
  SharedPreferences? preferences;
  bool busy = false;
  String? busyMessage;
  String? error;
  String _lastPath = '';
  String get lastPath => _lastPath;
  set lastPath(String path) {
    if (_lastPath == path) return;
    _cancelAutomaticSync();
    _lastPath = path;
    ++_pathGeneration;
    ++_presenceGeneration;
    _unlockSecretPath = null;
    _hasUnlockSecret = false;
    if (!_disposed) notifyListeners();
    if (_initialized && !_disposed) {
      unawaited(refreshUnlockSecretPresence());
    }
  }

  String? currentKeyFile;
  String syncState = 'SFTP vault';
  String? syncNotice;
  bool syncOnUnlock = true;
  bool syncAfterSave = true;
  Timer? _automaticSyncTimer;
  _SftpSyncContext? _pendingSync;
  bool _pendingSyncAfterSave = false;
  int _syncGeneration = 0;
  Future<bool>? _syncFuture;
  _SftpSyncContext? _activeSyncContext;

  // Sync still excludes writes, but the current local vault remains readable.
  bool get readsBlocked {
    final sync = _activeSyncContext;
    return busy && (sync == null || !_ownsSyncContext(sync));
  }

  String? sftpVaultPath;
  bool get hasSftpConnection =>
      vault != null &&
      vault!.path == sftpVaultPath &&
      [
        'host',
        'username',
        'remote_path',
      ].every((key) => (sftp[key]?.toString().trim() ?? '').isNotEmpty);
  String? selectedId;
  String? groupId;
  String _query = '';
  String? _queryPath;
  String get query => vault?.path == _queryPath ? _query : '';
  int lockMinutes = 5;
  bool backgroundLock = true;
  bool closeToTray = true;
  Future<void> _desktopWindowWrites = Future<void>.value();
  bool allowWeak = false;
  bool autofill = false;
  bool browserEnabled = false;
  BrowserExtension browserExtension = BrowserExtension.rwPass;
  int _browserRevision = 0;
  int get browserRevision => _browserRevision;
  Future<void> _browserSettingsWrites = Future<void>.value();
  int desktopUiScalePercent = 100;
  double desktopTreeWidth = 220;
  double desktopPropertiesHeight = 210;
  EntryColumnLayout _entryColumnLayout = EntryColumnLayout.defaults();
  EntryColumnLayout get entryColumnLayout => _entryColumnLayout;
  Future<void> _entryColumnWrites = Future<void>.value();
  Map<String, dynamic> generatorOptions = {};
  Map<String, dynamic> sftp = {};
  Map<String, dynamic> biometric = {'available': false};
  Map<String, dynamic> autofillInfo = {'available': false};
  Timer? _idleTimer;
  Timer? _clipboardTimer;
  String? _copiedValue;
  int _clipboardRevision = 0;
  Future<void> _clipboardOperations = Future<void>.value();
  bool _disposed = false;
  int _epoch = 0;
  bool _locking = false;
  String? recoveryPath;
  bool needsRecovery = false;
  bool _initialized = false;
  bool _hasUnlockSecret = false;
  String? _unlockSecretPath;
  int _pathGeneration = 0;
  int _presenceGeneration = 0;
  int _operationRevision = 0;
  int _nativeGeneration = 0;
  final _preparedFingerprints = <String>{};
  int? _biometricUnlockOwner;
  bool _biometricUnlockCoreStarted = false;
  int? _nativeOwner;
  String? _nativeMethod;
  Completer<void>? _nativeCancellation;

  int get operationRevision => _operationRevision;
  int get sessionRevision => _epoch;
  bool get biometricSetupPending =>
      _nativeMethod == 'storeUnlockSecret' ||
      _nativeMethod == 'prepareUnlockSecret';

  bool get supportsFingerprintPreparation =>
      biometric['prepareUnlockSecret'] == true;

  Future<String?> prepareFingerprintUnlock(String path) async {
    String? authorization;
    final ok = await run(() async {
      authorization = await _biometricCall<String>('prepareUnlockSecret', {
        'vaultId': _unlockId(path),
        'allowWeak': allowWeak,
      });
      if (authorization == null || authorization!.isEmpty) {
        throw const CoreException('Fingerprint setup could not be completed.');
      }
    });
    if (!ok) {
      if (authorization != null) discardFingerprintPreparation(authorization!);
      return null;
    }
    _preparedFingerprints.add(authorization!);
    return authorization;
  }

  void discardFingerprintPreparation(String authorization) {
    _preparedFingerprints.remove(authorization);
    unawaited(
      platform
          .invoke('discardUnlockPreparation', {'authorization': authorization})
          .timeout(nativeMetadataTimeout)
          .catchError((Object _) => null),
    );
  }

  void cancelBiometricSetup() {
    if (!biometricSetupPending) return;
    if (vault == null && _nativeMethod == 'storeUnlockSecret') {
      // Prepared storage runs after core validation but before UI exposure.
      // Cancelling here must lock that hidden core vault as well.
      unawaited(lock());
      return;
    }
    ++_operationRevision;
    _cancelNativeBiometric();
    busy = false;
    busyMessage = null;
    error = null;
    if (!_disposed) notifyListeners();
  }

  bool _ownsOperation(int revision) =>
      !_disposed && revision == _operationRevision;

  void _cancelNativeBiometric() {
    if (_nativeCancellation == null) return;
    final cancellation = _nativeCancellation!;
    _nativeCancellation = null;
    _nativeOwner = null;
    _nativeMethod = null;
    ++_nativeGeneration;
    if (!cancellation.isCompleted) cancellation.complete();
    // Optional on platforms without an explicit cancellation method. Do not
    // await native cleanup before shielding the vault or releasing UI ownership.
    unawaited(
      platform
          .invoke('cancelBiometricOperation')
          .timeout(nativeMetadataTimeout)
          .catchError((Object _) => null),
    );
  }

  Future<T?> _biometricCall<T>(
    String method,
    Map<String, dynamic> arguments,
  ) async {
    final owner = _operationRevision;
    final generation = ++_nativeGeneration;
    final cancellation = Completer<void>();
    _nativeOwner = owner;
    _nativeMethod = method;
    _nativeCancellation = cancellation;
    final label = biometric['label']?.toString() ?? 'biometric';
    busyMessage = arguments.containsKey('authorization')
        ? 'Saving fingerprint unlock…'
        : method == 'storeUnlockSecret' || method == 'prepareUnlockSecret'
        ? label.toLowerCase().contains('finger')
              ? 'Touch your fingerprint reader to enable fingerprint unlock…'
              : 'Complete $label authentication to enable biometric unlock…'
        : 'Complete biometric authentication to unlock your vault…';
    if (!_disposed) notifyListeners();
    try {
      return await Future.any<T?>([
        platform.invoke<T>(method, arguments),
        cancellation.future.then<T?>(
          (_) => throw PlatformException(code: 'authentication_cancelled'),
        ),
      ]).timeout(
        biometricTimeout,
        onTimeout: () {
          // An old timeout must never cancel a newer native authentication.
          if (_ownsOperation(owner) && generation == _nativeGeneration) {
            _cancelNativeBiometric();
          }
          throw PlatformException(
            code: 'platform_timeout',
            message:
                'Biometric operation timed out. Try again or use your password.',
          );
        },
      );
    } finally {
      if (_nativeOwner == owner && _nativeGeneration == generation) {
        _nativeOwner = null;
        _nativeMethod = null;
        _nativeCancellation = null;
        if (_ownsOperation(owner)) {
          busyMessage = null;
          notifyListeners();
        }
      }
    }
  }

  bool get hasSavedUnlockSecret =>
      lastPath.isNotEmpty && _unlockSecretPath == lastPath && _hasUnlockSecret;

  bool get canBiometricUnlock =>
      biometric['available'] == true &&
      hasSavedUnlockSecret &&
      (biometric['weak'] != true || allowWeak);

  String _unlockId(String path) =>
      preferences?.getString('iosUnlockId:$path') ?? path;

  /// Checks native key metadata only; this never requests authentication.
  /// Failed probes preserve a previously confirmed key for this same vault.
  Future<bool?> refreshUnlockSecretPresence({bool throwOnError = false}) async {
    if (_disposed) return null;
    final path = lastPath;
    final generation = ++_presenceGeneration;
    try {
      final present = path.isEmpty
          ? false
          : await platform
                .invoke<bool>('hasUnlockSecret', {'vaultId': _unlockId(path)})
                .timeout(nativeMetadataTimeout);
      if (present == null) return null;
      if (_disposed || generation != _presenceGeneration || path != lastPath) {
        return null;
      }
      _unlockSecretPath = path;
      _hasUnlockSecret = present;
      notifyListeners();
      return present;
    } catch (_) {
      if (_disposed || generation != _presenceGeneration || path != lastPath) {
        return null;
      }
      if (throwOnError) rethrow;
      return null;
    }
  }

  /// Probe the selected file without changing the recent vault or authenticating.
  Future<bool?> unlockSecretPresenceFor(
    String path, {
    bool throwOnError = false,
  }) async {
    if (_disposed || path.isEmpty) return false;
    final generation = path == lastPath ? ++_presenceGeneration : null;
    try {
      final present = await platform
          .invoke<bool>('hasUnlockSecret', {'vaultId': _unlockId(path)})
          .timeout(nativeMetadataTimeout);
      if (_disposed) return null;
      if (present != null &&
          path == lastPath &&
          generation == _presenceGeneration) {
        _unlockSecretPath = path;
        _hasUnlockSecret = present;
        notifyListeners();
      }
      // An overlapping resume-time refresh may supersede the cache update, but
      // does not invalidate this exact-file authentication metadata result.
      return present;
    } catch (_) {
      if (throwOnError) rethrow;
      return null;
    }
  }

  /// Cancel only an active unlock. Lock also serializes behind any core open,
  /// so a late successful native/core response cannot expose the vault.
  Future<void> cancelBiometricUnlock() async {
    final owner = _biometricUnlockOwner;
    if (owner == null || !_ownsOperation(owner)) return;
    if (_biometricUnlockCoreStarted) {
      await lock();
    } else {
      // During metadata/reader work the core still belongs to the prior vault.
      // Release the prompt without closing that vault or accepting late results.
      ++_operationRevision;
      _cancelNativeBiometric();
      busy = false;
      busyMessage = null;
      error = null;
      notifyListeners();
    }
  }

  void _missingUnlockSecret(String path) {
    if (_disposed || lastPath != path) return;
    ++_presenceGeneration;
    _unlockSecretPath = path;
    _hasUnlockSecret = false;
    notifyListeners();
  }

  Future<void> deleteSavedUnlockSecret() async {
    final path = lastPath;
    if (path.isEmpty) return;
    final removed = await platform
        .invoke<bool>('deleteUnlockSecret', {'vaultId': _unlockId(path)})
        .timeout(nativeMetadataTimeout);
    if (removed != true) {
      throw const CoreException('The saved unlock key could not be removed.');
    }
    _missingUnlockSecret(path);
    await refreshUnlockSecretPresence();
  }

  Future<void> initialize() async {
    preferences = await SharedPreferences.getInstance();
    if (Platform.isIOS && preferences!.containsKey('lastPath')) {
      try {
        await restoreIosVaultPaths(
          preferences!,
          await vaultDocumentsDirectory(),
          hasSavedKey: (id) async {
            try {
              return await platform
                  .invoke<bool>('hasUnlockSecret', {'vaultId': id})
                  .timeout(nativeMetadataTimeout);
            } catch (_) {
              return null;
            }
          },
        );
      } on FileSystemException {
        // Never block startup if iOS has not made protected files available.
      } on MissingPlatformDirectoryException {
        // Keep the original references if Documents is temporarily unavailable.
      }
    }
    lastPath = preferences!.getString('lastPath') ?? '';
    lockMinutes = preferences!.getInt('lockMinutes') ?? 5;
    backgroundLock = preferences!.getBool('backgroundLock') ?? true;
    syncOnUnlock = preferences!.getBool('syncOnUnlock') ?? true;
    syncAfterSave = preferences!.getBool('syncAfterSave') ?? true;
    final savedCloseToTray = preferences!.get('closeToTray');
    closeToTray = savedCloseToTray is bool ? savedCloseToTray : true;
    allowWeak = preferences!.getBool('allowWeak') ?? false;
    autofill = preferences!.getBool('autofill') ?? false;
    browserEnabled = preferences!.getBool('browserEnabled') ?? false;
    browserExtension = BrowserExtension.fromPreference(
      preferences!.get('browserExtension'),
    );
    if (MacFileAccess.sandboxed) browserExtension = BrowserExtension.keepassxc;
    desktopUiScalePercent = _normalizeUiScale(
      preferences!.getInt('desktopUiScalePercent') ?? 100,
    );
    desktopTreeWidth = _paneSize(
      preferences!.getDouble('desktopTreeWidth') ?? 220,
      140,
      480,
      220,
    );
    desktopPropertiesHeight = _paneSize(
      preferences!.getDouble('desktopPropertiesHeight') ?? 210,
      100,
      1200,
      210,
    );
    // Read untyped first: a damaged or older preference may not be a string.
    final savedColumns = preferences!.get('desktopEntryColumns');
    _entryColumnLayout = EntryColumnLayout.defaults();
    if (savedColumns is String && savedColumns.length <= 65536) {
      try {
        _entryColumnLayout = EntryColumnLayout.fromJson(
          jsonDecode(savedColumns),
        );
      } on FormatException {
        // Presentation settings must never prevent opening a vault.
      }
    }
    final savedGenerator = preferences!.getString('generatorOptions');
    if (savedGenerator != null) {
      try {
        final decoded = jsonDecode(savedGenerator);
        if (decoded is Map<String, dynamic>) {
          generatorOptions = _generatorSettings(decoded);
        }
      } on FormatException {
        // A damaged preference should not prevent opening a vault.
      }
    }
    sftp = {};
    final saved = preferences!.get('sftp');
    if (saved is String) {
      try {
        final decoded = jsonDecode(saved);
        if (decoded is Map<String, dynamic>) {
          sftp = sftpConfiguration(decoded, includeSecrets: false);
        }
      } on FormatException {
        // Invalid connection preferences should not prevent using local vaults.
      }
    }
    sftpVaultPath = preferences!.getString('sftpVaultPath');
    if (MacFileAccess.sandboxed && sftp['private_key_path'] is String) {
      await MacFileAccess.authorize(sftp['private_key_path'] as String);
    }
    try {
      biometric = await platform
          .status('biometricStatus')
          .timeout(nativeMetadataTimeout);
    } catch (_) {}
    try {
      autofillInfo = await platform
          .status('autofillStatus')
          .timeout(nativeMetadataTimeout);
    } catch (_) {}
    _initialized = true;
    await refreshUnlockSecretPresence();
    if (_disposed) return;
    notifyListeners();
  }

  Future<bool> run(
    Future<void> Function() action, {
    bool reportError = true,
  }) async {
    if (_disposed || busy || _locking) return false;
    final revision = ++_operationRevision;
    busy = true;
    busyMessage = null;
    if (reportError) error = null;
    notifyListeners();
    try {
      await action();
      return _ownsOperation(revision);
    } catch (e) {
      if (reportError && _ownsOperation(revision)) {
        error = e is PlatformException ? (e.message ?? e.code) : e.toString();
      }
      return false;
    } finally {
      if (_ownsOperation(revision)) {
        busy = false;
        busyMessage = null;
        notifyListeners();
        _schedulePendingSync();
      }
    }
  }

  Future<void> accept(dynamic data, {int? epoch, bool resetIdle = true}) async {
    if (_disposed || (epoch != null && epoch != _epoch)) return;
    if (vault?.path != data['path']) syncState = 'SFTP vault';
    if (_queryPath != data['path']) _query = '';
    _queryPath = data['path'];
    vault = Vault(Map<String, dynamic>.from(data));
    lastPath = vault!.path;
    if (currentKeyFile != null) {
      await preferences?.setString('keyFile:$lastPath', currentKeyFile!);
    }
    autofill =
        preferences?.getBool('autofill') == true &&
        preferences?.getString('autofillVault') == lastPath;
    await preferences?.setString('lastPath', lastPath);
    if (!vault!.entries.any((e) => e.id == selectedId)) selectedId = null;
    if (!vault!.groups.any((g) => g.id == groupId)) groupId = null;
    if (resetIdle) touch();
    if (_disposed || (epoch != null && epoch != _epoch)) return;
    if (autofill) {
      try {
        await publishAutofill();
      } catch (_) {
        /* Vault remains usable. */
      }
    }
    notifyListeners();
  }

  Future<bool> unlock(
    String path,
    String password, {
    bool create = false,
    String name = 'My vault',
    bool remember = false,
    String? fingerprintAuthorization,
    String? keyFilePath,
  }) {
    if (needsRecovery) {
      error = 'Save an encrypted recovery copy before opening another vault.';
      notifyListeners();
      return Future.value(false);
    }
    ++_browserRevision;
    notifyListeners();
    final epoch = _epoch;
    return _afterUnlock(
      run(() async {
        final revision = _operationRevision;
        final data = await core.call(create ? 'create' : 'open', {
          'path': path,
          if (password.isNotEmpty || keyFilePath == null) 'password': password,
          if (create) 'name': name,
          if (keyFilePath != null) 'key_file_path': keyFilePath,
        });
        if (epoch != _epoch) return;
        // A prepared fingerprint is consumed only after the password/key file
        // opens the core successfully, and before showing the unlocked vault.
        if (remember && fingerprintAuthorization != null) {
          try {
            final stored = await _biometricCall<bool>('storeUnlockSecret', {
              'vaultId': _unlockId(path),
              'secret': password,
              'allowWeak': allowWeak,
              'authorization': fingerprintAuthorization,
            });
            if (epoch != _epoch || !_ownsOperation(revision)) return;
            if (stored != true) {
              error = 'Vault opened. Fingerprint unlock could not be saved.';
            }
          } on PlatformException catch (e) {
            if (epoch != _epoch || !_ownsOperation(revision)) return;
            error = 'Vault opened. ${_unlockError(e)}';
          }
        }
        currentKeyFile = keyFilePath;
        if (keyFilePath == null) await preferences?.remove('keyFile:$path');
        await accept(data, epoch: epoch);
        if (epoch == _epoch &&
            remember &&
            fingerprintAuthorization == null &&
            biometric['available'] == true) {
          bool? stored;
          try {
            stored = await _biometricCall<bool>('storeUnlockSecret', {
              'vaultId': _unlockId(path),
              'secret': password,
              'allowWeak': allowWeak,
            });
          } on PlatformException catch (e) {
            if (epoch != _epoch || !_ownsOperation(revision)) return;
            error = 'Vault opened. ${_unlockError(e)}';
            return;
          }
          if (epoch != _epoch || !_ownsOperation(revision)) return;
          if (stored != true) {
            error =
                'Vault opened. Biometric unlock could not be enabled on this device.';
          } else {
            await refreshUnlockSecretPresence();
          }
        }
      }),
      path: path,
      epoch: epoch,
      enabled: !create,
    );
  }

  Future<bool> biometricUnlock({String? vaultPath}) {
    if (needsRecovery) {
      error = 'Save an encrypted recovery copy before opening another vault.';
      notifyListeners();
      return Future.value(false);
    }
    if (busy || _locking) return Future.value(false);
    ++_browserRevision;
    notifyListeners();
    final epoch = _epoch;
    final path = vaultPath ?? lastPath;
    final pathGeneration = _pathGeneration;
    return _afterUnlock(
      run(() async {
        final owner = _operationRevision;
        _biometricUnlockOwner = owner;
        _biometricUnlockCoreStarted = false;
        bool current() =>
            _ownsOperation(owner) &&
            epoch == _epoch &&
            pathGeneration == _pathGeneration;
        Future<void> cancelIfOwned() async {
          if (_biometricUnlockOwner == owner && _ownsOperation(owner)) {
            await cancelBiometricUnlock();
          }
        }

        try {
          String? password;
          try {
            final present = await unlockSecretPresenceFor(
              path,
              throwOnError: true,
            );
            if (!current()) {
              await cancelIfOwned();
              return;
            }
            if (present == null) {
              throw PlatformException(
                code: 'platform_error',
                message:
                    'Saved unlock key status could not be checked. Try again, or use your password.',
              );
            }
            if (!present) {
              throw PlatformException(code: 'unlock_key_missing');
            }
            if (biometric['available'] != true) {
              throw PlatformException(code: 'fingerprint_unavailable');
            }
            if (biometric['weak'] == true && !allowWeak) {
              throw PlatformException(code: 'weaker_unlock_disabled');
            }
            password = await _biometricCall<String>('readUnlockSecret', {
              'vaultId': _unlockId(path),
              'allowWeak': allowWeak,
            });
          } on PlatformException catch (e) {
            if (!current()) {
              await cancelIfOwned();
              return;
            }
            if (e.code == 'unlock_key_missing') _missingUnlockSecret(path);
            throw CoreException(_unlockError(e), e.code);
          }
          if (!current()) {
            await cancelIfOwned();
            return;
          }
          if (password == null) {
            _missingUnlockSecret(path);
            throw const CoreException(
              'No saved unlock key is available for this vault. Open it with your password and enable biometric unlock.',
              'unlock_key_missing',
            );
          }
          final keyFile = preferences?.getString('keyFile:$path');
          dynamic data;
          try {
            _biometricUnlockCoreStarted = true;
            data = await core.call('open', {
              'path': path,
              if (password.isNotEmpty || keyFile == null) 'password': password,
              if (keyFile != null) 'key_file_path': keyFile,
            });
          } catch (_) {
            if (!current()) {
              await cancelIfOwned();
              return;
            }
            rethrow;
          }
          if (!current()) {
            await cancelIfOwned();
            return;
          }
          currentKeyFile = keyFile;
          // The successful unlock now owns the vault. Prompt disposal must not
          // cancel it while accept persists metadata or publishes autofill.
          _biometricUnlockOwner = null;
          _biometricUnlockCoreStarted = false;
          await accept(data, epoch: epoch);
        } finally {
          if (_biometricUnlockOwner == owner) {
            _biometricUnlockOwner = null;
            _biometricUnlockCoreStarted = false;
          }
        }
      }),
      path: path,
      epoch: epoch,
    );
  }

  static String _unlockError(PlatformException error) => switch (error.code) {
    'unlock_key_missing' =>
      'No saved unlock key is available for this vault. Open it with your password and enable biometric unlock.',
    'fingerprint_no_match' =>
      'Fingerprint not recognized. Try again, or open with your password.',
    'fingerprint_timeout' =>
      'Fingerprint check timed out. Try again, or open with your password.',
    'fingerprint_unavailable' =>
      'Fingerprint unlock is unavailable. Open this vault with your password.',
    'fingerprint_busy' =>
      'The fingerprint reader is busy. Finish the other check, then try again.',
    'weaker_unlock_disabled' =>
      'Enable convenience unlock in Settings → Security before using this saved key.',
    'authorization_expired' =>
      'Fingerprint confirmation expired. Lock the vault and enable fingerprint unlock again.',
    'platform_timeout' =>
      'Biometric authentication timed out. Try again or use your password.',
    'authentication_cancelled' => 'Biometric authentication was cancelled.',
    _ =>
      error.message ??
          'Biometric unlock failed. Try again or use your password.',
  };

  Future<void> lock() async {
    if (_locking) return;
    _locking = true;
    _cancelAutomaticSync();
    ++_epoch;
    for (final ticket in _preparedFingerprints.toList()) {
      discardFingerprintPreparation(ticket);
    }
    ++_operationRevision;
    _cancelNativeBiometric();
    busy = true;
    busyMessage = 'Locking vault…';
    _idleTimer?.cancel();
    vault = null;
    selectedId = null;
    groupId = null;
    sftp.remove('password');
    sftp.remove('private_key_passphrase');
    notifyListeners();
    try {
      try {
        await clearClipboard().timeout(nativeMetadataTimeout);
      } catch (_) {
        // Clipboard service failure must not prevent securing the core.
      }
      final status = await core.call('status');
      if (status['unlocked'] == true) {
        if (status['dirty'] == true) {
          try {
            await core.call('save');
          } catch (_) {
            final directory = await vaultDocumentsDirectory();
            recoveryPath =
                '${directory.path}/RW-Pass-Recovery-${DateTime.now().microsecondsSinceEpoch}.kdbx';
            await core.call('save_as', {'path': recoveryPath});
            lastPath = recoveryPath!;
            if (currentKeyFile != null) {
              await preferences?.setString(
                'keyFile:$lastPath',
                currentKeyFile!,
              );
            }
            await preferences?.setString('lastPath', lastPath);
            error =
                'Changes were protected in an encrypted recovery copy: $recoveryPath';
          }
        }
        await core.call('lock');
        needsRecovery = false;
      }
    } catch (e) {
      needsRecovery = true;
      error =
          'Could not finish locking securely: $e. Your changes remain in memory. '
          'Keep the app running and save an encrypted recovery copy before opening another vault.';
    } finally {
      _locking = false;
      busy = false;
      busyMessage = null;
      unawaited(refreshUnlockSecretPresence());
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> recover(String path) => run(() async {
    await core.call('save_as', {'path': path});
    await core.call('lock');
    needsRecovery = false;
    lastPath = path;
    if (currentKeyFile != null) {
      await preferences?.setString('keyFile:$path', currentKeyFile!);
    }
    await preferences?.setString('lastPath', path);
  });

  void touch() {
    _idleTimer?.cancel();
    if (vault != null) _idleTimer = Timer(Duration(minutes: lockMinutes), lock);
  }

  List<VaultEntry> get filteredEntries {
    final entries =
        vault?.entries
            .where(
              (entry) =>
                  (query.isNotEmpty ||
                      groupId == null ||
                      entry.groupId == groupId) &&
                  entry.matches(query),
            )
            .toList() ??
        [];
    entries.sort(
      (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
    );
    return entries;
  }

  VaultEntry? get selected {
    for (final entry in vault?.entries ?? <VaultEntry>[]) {
      if (entry.id == selectedId) return entry;
    }
    return null;
  }

  void select(String? id) {
    selectedId = id;
    touch();
    notifyListeners();
  }

  void selectGroup(String? id) {
    groupId = id;
    selectedId = null;
    _query = '';
    touch();
    notifyListeners();
  }

  void search(String value) {
    _queryPath = vault?.path;
    _query = value;
    touch();
    notifyListeners();
  }

  // Insertion slots refer to the destination's children before removing the
  // dragged group, matching the tree's between-row drop indicator.
  bool canMoveGroup(String id, String parentId, {int? index}) {
    if (busy || _locking || vault == null) return false;
    final groups = {for (final group in vault!.groups) group.id: group};
    final source = groups[id];
    if (source == null ||
        source.parentId == null ||
        !groups.containsKey(parentId)) {
      return false;
    }
    final visited = <String>{};
    String? ancestor = parentId;
    while (ancestor != null) {
      if (ancestor == id || !visited.add(ancestor)) return false;
      ancestor = groups[ancestor]?.parentId;
    }
    final siblings = vault!.groups
        .where((g) => g.parentId == parentId)
        .toList();
    if (index != null && (index < -1 || index > siblings.length)) return false;
    final slot = index == null || index == -1 ? siblings.length : index;
    if (source.parentId == parentId) {
      final oldIndex = siblings.indexWhere((g) => g.id == id);
      final newIndex = slot > oldIndex ? slot - 1 : slot;
      if (newIndex == oldIndex) return false;
    }
    return true;
  }

  Future<bool> moveGroup(String id, String parentId, {int? index}) {
    if (!canMoveGroup(id, parentId, index: index)) return Future.value(false);
    return mutate('move_group', {
      'id': id,
      'parent_id': parentId,
      if (index != null) 'index': index,
    });
  }

  Future<bool> sortGroups(String id, {bool descending = false}) {
    if (busy ||
        _locking ||
        vault == null ||
        !vault!.groups.any((g) => g.id == id) ||
        !vault!.groups.any((g) => g.parentId == id)) {
      return Future.value(false);
    }
    return mutate('sort_groups', {'id': id, 'descending': descending});
  }

  bool canMoveEntries(List<String> ids, String groupId) {
    if (busy ||
        _locking ||
        vault == null ||
        ids.isEmpty ||
        !vault!.groups.any((group) => group.id == groupId)) {
      return false;
    }
    final entries = {for (final entry in vault!.entries) entry.id: entry};
    if (ids.any((id) => !entries.containsKey(id))) return false;
    return ids.any((id) => entries[id]!.groupId != groupId);
  }

  Future<bool> moveEntries(List<String> ids, String groupId) async {
    if (!canMoveEntries(ids, groupId)) return false;
    final epoch = _epoch;
    final result = await mutate('move_entries', {
      'ids': ids.toSet().toList(),
      'group_id': groupId,
    });
    // Stay in the source view. A moved entry may still be visible in a global
    // search; otherwise clear its properties even if saving reported a conflict.
    if (epoch == _epoch &&
        vault != null &&
        selectedId != null &&
        !filteredEntries.any((entry) => entry.id == selectedId)) {
      select(null);
    }
    return result;
  }

  Future<bool> mutate(String op, Map<String, dynamic> args) {
    final epoch = _epoch;
    return run(() async {
      await accept(await core.call(op, args), epoch: epoch);
      if (epoch != _epoch) return;
      await accept(await core.call('save'), epoch: epoch);
      notifyLocalSave(session: epoch, path: vault?.path);
    });
  }

  Future<bool> saveCopy(String path) {
    _cancelAutomaticSync();
    final epoch = _epoch;
    return run(() async {
      await accept(await core.call('save_as', {'path': path}), epoch: epoch);
    });
  }

  bool ownsEntrySession(String id, int session) =>
      !_disposed &&
      !_locking &&
      session == _epoch &&
      (vault?.entries.any((entry) => entry.id == id) ?? false);

  Future<Map<String, dynamic>> _otpRead(
    String op,
    String id,
    int session, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (!ownsEntrySession(id, session)) {
      throw const CoreException('Unlock the vault to use its one-time codes.');
    }
    final result = await core.call(op, {'id': id, ...args});
    if (!ownsEntrySession(id, session)) {
      throw const CoreException('The vault session has ended.');
    }
    // Background refreshes never prolong the vault's auto-lock timer.
    return Map<String, dynamic>.from(result as Map);
  }

  Future<Map<String, dynamic>> entryStrength(String id, int session) async {
    if (!ownsEntrySession(id, session)) {
      throw const CoreException(
        'Unlock the vault to inspect password strength.',
      );
    }
    final result = await core.call('entry_strength', {'id': id});
    if (!ownsEntrySession(id, session)) {
      throw const CoreException('The vault session has ended.');
    }
    // Reading metadata must not prolong automatic locking or save the vault.
    return Map<String, dynamic>.from(result as Map);
  }

  Future<Map<String, dynamic>> otpCode(String id, int session) =>
      _otpRead('otp_code', id, session);

  Future<Map<String, dynamic>> otpSettings(String id, int session) =>
      _otpRead('otp_get', id, session);

  Future<Map<String, dynamic>> previewOtp(
    String id,
    int session,
    Map<String, dynamic> config,
  ) => _otpRead('otp_preview', id, session, {'config': config});

  Future<bool> setOtp(String id, int session, Map<String, dynamic> config) {
    if (!ownsEntrySession(id, session)) return Future.value(false);
    return mutate('otp_set', {'id': id, 'config': config});
  }

  Future<bool> removeOtp(String id, int session) {
    if (!ownsEntrySession(id, session)) return Future.value(false);
    return mutate('otp_remove', {'id': id});
  }

  Future<void> copyOtp(String id, int session) async {
    int? validUntil;
    bool notExpired() =>
        validUntil == null ||
        DateTime.now().millisecondsSinceEpoch ~/ 1000 < validUntil!;
    try {
      await _copyClipboard(
        '',
        stillValid: () => ownsEntrySession(id, session) && notExpired(),
        // Resolve only once this operation owns the clipboard queue, so a slow
        // earlier clipboard call cannot age a fetched code before writing.
        resolveValue: () async {
          final result = await otpCode(id, session);
          final deadline = result['valid_until'];
          if (deadline is int) validUntil = deadline;
          return result['code'] as String;
        },
      );
    } on CoreException {
      if (ownsEntrySession(id, session) && !notExpired()) {
        throw const CoreException(
          'The one-time code expired before copying. Try again.',
        );
      }
      rethrow;
    }
  }

  Future<String> generate({
    int length = 24,
    bool uppercase = true,
    bool lowercase = true,
    bool digits = true,
    bool symbols = true,
  }) async {
    final result = await core.call('generate', {
      'length': length,
      'uppercase': uppercase,
      'lowercase': lowercase,
      'digits': digits,
      'symbols': symbols,
    });
    touch();
    return result['password'] as String;
  }

  Future<Map<String, dynamic>> generatePassword(
    Map<String, dynamic> options,
  ) async {
    final clean = _generatorSettings(options);
    final mode = clean['mode'] ?? 'password';
    final fields = mode == 'passphrase'
        ? ['word_count', 'separator', 'word_case']
        : [
            'length',
            'character_groups',
            'additional_chars',
            'excluded_chars',
            'exclude_similar',
            'ensure_each_group',
          ];
    final result = await core.call('generate', {
      'mode': mode,
      for (final key in fields)
        if (clean.containsKey(key)) key: clean[key],
    });
    if (!_disposed) touch();
    return Map<String, dynamic>.from(result as Map);
  }

  void rememberGeneratorOptions(Map<String, dynamic> options) {
    generatorOptions = _generatorSettings(options);
    // Only configuration is persisted, never generated output or strength data.
    final prefs = preferences;
    if (prefs != null) {
      unawaited(
        prefs.setString('generatorOptions', jsonEncode(generatorOptions)),
      );
    }
  }

  static Map<String, dynamic> _generatorSettings(Map<String, dynamic> options) {
    final result = <String, dynamic>{};
    for (final key in [
      'mode',
      'additional_chars',
      'excluded_chars',
      'separator',
      'word_case',
    ]) {
      final value = options[key];
      if (value is String) result[key] = value;
    }
    for (final key in ['length', 'word_count']) {
      final value = options[key];
      if (value is int) result[key] = value;
    }
    for (final key in [
      'advanced',
      'basic_symbols',
      'exclude_similar',
      'ensure_each_group',
    ]) {
      final value = options[key];
      if (value is bool) result[key] = value;
    }
    final groups = options['character_groups'];
    if (groups is List && groups.every((value) => value is String)) {
      result['character_groups'] = List<String>.from(groups);
    }
    return result;
  }

  Future<T> _clipboardOperation<T>(Future<T> Function() operation) {
    final pending = _clipboardOperations.then((_) => operation());
    // Recover the queue after a platform error; the original caller still
    // receives that error. Serialization prevents an old cleanup erasing a
    // newer copy while an earlier platform write is completing.
    _clipboardOperations = pending.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return pending;
  }

  Future<void> copy(String value) => _copyClipboard(value);

  Future<void> _copyClipboard(
    String value, {
    bool Function()? stillValid,
    Future<String> Function()? resolveValue,
  }) {
    final revision = ++_clipboardRevision;
    return _clipboardOperation(() async {
      bool valid() =>
          !_disposed &&
          revision == _clipboardRevision &&
          (stillValid?.call() ?? true);
      if (!valid()) {
        if (stillValid != null) {
          throw const CoreException('The one-time code copy was cancelled.');
        }
        return;
      }
      final copiedValue = resolveValue == null ? value : await resolveValue();
      if (!valid()) {
        if (stillValid != null) {
          throw const CoreException('The one-time code copy was cancelled.');
        }
        return;
      }
      await Clipboard.setData(ClipboardData(text: copiedValue));
      if (!valid()) {
        // A lock or another copy can happen during the platform await. Newer
        // local writes are queued behind this value-scoped cleanup.
        if ((await Clipboard.getData(Clipboard.kTextPlain))?.text ==
            copiedValue) {
          await Clipboard.setData(const ClipboardData(text: ''));
        }
        if (stillValid != null) {
          throw const CoreException('The one-time code copy was cancelled.');
        }
        return;
      }
      _copiedValue = copiedValue;
      _clipboardTimer?.cancel();
      _clipboardTimer = Timer(const Duration(seconds: 30), clearClipboard);
      touch();
    });
  }

  Future<void> clearClipboard() {
    ++_clipboardRevision;
    _clipboardTimer?.cancel();
    final copied = _copiedValue;
    _copiedValue = null;
    return _clipboardOperation(() async {
      if (copied == null) return;
      try {
        if ((await Clipboard.getData(Clipboard.kTextPlain))?.text == copied) {
          await Clipboard.setData(const ClipboardData(text: ''));
        }
      } catch (_) {
        /* Clipboard can be unavailable while backgrounded. */
      }
    });
  }

  Future<String> _managedSftpKeyDirectory() async {
    // Resolve each time: mobile sandbox locations can change after upgrades.
    final support = await _applicationSupportDirectory();
    await support.create(recursive: true);
    // The core creates this final directory with private permissions.
    return '${support.path}${Platform.pathSeparator}ssh';
  }

  Future<Map<String, dynamic>> ensureManagedSftpKey() =>
      (() async {
        final directory = await _managedSftpKeyDirectory();
        final response = await core.call('sftp_key_ensure', {
          'directory': directory,
        });
        final result = Map<String, dynamic>.from(response as Map);
        final publicKey = result['public_key'];
        final fingerprint = result['fingerprint'];
        if (publicKey is! String ||
            !publicKey.startsWith('ssh-ed25519 ') ||
            publicKey.trim().contains('\n') ||
            fingerprint is! String ||
            !fingerprint.startsWith('SHA256:')) {
          throw const CoreException(
            'The SSH key service returned an invalid public key.',
          );
        }
        return {'public_key': publicKey, 'fingerprint': fingerprint};
      })().timeout(
        sftpKeyTimeout,
        onTimeout: () => throw const CoreException(
          'Preparing the SSH key timed out. Try again.',
        ),
      );

  Future<Map<String, dynamic>> resolveSftpConfig([
    Map<String, dynamic>? config,
  ]) async {
    final resolved = sftpConfiguration(config ?? sftp);
    if (SftpAuthMethod.fromConfig(resolved) == SftpAuthMethod.managedKey) {
      resolved['managed_key_directory'] = await _managedSftpKeyDirectory();
    }
    return resolved;
  }

  Future<Map<String, dynamic>> downloadSftp(
    Map<String, dynamic> config, {
    required String cachePath,
  }) async {
    final resolved = await resolveSftpConfig(config);
    try {
      final result = await core.call('sftp_download', {
        'config': resolved,
        'cache_path': cachePath,
      });
      return Map<String, dynamic>.from(result as Map);
    } finally {
      resolved.clear();
    }
  }

  void configureSftp(Map<String, dynamic> config, {String? cachePath}) {
    if (_activeSyncContext != null && busy) {
      throw StateError(
        'Wait for the current SFTP sync to finish before changing its connection.',
      );
    }
    final selected = sftpConfiguration(config);
    if (!mapEquals(sftp, selected) || cachePath != null) {
      _cancelAutomaticSync();
    }
    final endpointChanged = [
      'host',
      'port',
      'username',
      'remote_path',
    ].any((key) => sftp[key] != selected[key]);
    if (endpointChanged || cachePath != null) {
      sftpVaultPath = cachePath;
      syncState = 'SFTP vault';
    }
    sftp = selected;
  }

  Future<void> saveSettings() async {
    await preferences?.setInt('lockMinutes', lockMinutes);
    await preferences?.setBool('backgroundLock', backgroundLock);
    await preferences?.setBool('syncOnUnlock', syncOnUnlock);
    await preferences?.setBool('syncAfterSave', syncAfterSave);
    await setCloseToTray(closeToTray);
    await preferences?.setBool('allowWeak', allowWeak);
    // Autofill's independent snapshot is changed only by explicit publishing
    // or clearing, not by saving unrelated settings for a different vault.
    await preferences?.setBool('browserEnabled', browserEnabled);
    await preferences?.setString('browserExtension', browserExtension.id);
    // Only public connection metadata is persisted. Authentication secrets stay
    // in memory for this unlocked session and never enter SharedPreferences.
    final publicConfig = sftpConfiguration(sftp, includeSecrets: false);
    await preferences?.setString('sftp', jsonEncode(publicConfig));
    if (sftpVaultPath == null) {
      await preferences?.remove('sftpVaultPath');
    } else {
      await preferences?.setString('sftpVaultPath', sftpVaultPath!);
    }
    touch();
    notifyListeners();
  }

  Future<void> setBrowserIntegration({
    bool? enabled,
    BrowserExtension? extension,
  }) {
    if (_disposed) return Future<void>.value();
    browserEnabled = enabled ?? browserEnabled;
    browserExtension = extension ?? browserExtension;
    ++_browserRevision;
    final savedEnabled = browserEnabled;
    final savedMode = browserExtension.id;
    final write = _browserSettingsWrites.then((_) async {
      await preferences?.setBool('browserEnabled', savedEnabled);
      await preferences?.setString('browserExtension', savedMode);
    });
    _browserSettingsWrites = write.catchError((Object _) {});
    notifyListeners();
    return write;
  }

  bool _ownsBrowserConnectionSession(int session, String path) =>
      !_disposed &&
      !_locking &&
      session == _epoch &&
      vault != null &&
      vault!.path == path;

  Future<List<String>> browserConnections(int session, String path) async {
    if (!_ownsBrowserConnectionSession(session, path)) {
      throw const CoreException('Unlock this vault to manage its browsers.');
    }
    final result = await core
        .call('browser_connections')
        .timeout(nativeMetadataTimeout);
    if (!_ownsBrowserConnectionSession(session, path)) {
      throw const CoreException('The vault session has ended.');
    }
    // Retain only connection names, never extra fields from a core response.
    final connections = (result as Map)['connections'] as List;
    return List<String>.unmodifiable(
      connections.map((connection) => (connection as Map)['id'] as String),
    );
  }

  Future<bool> removeBrowserConnection(String id, int session, String path) {
    if (busy || !_ownsBrowserConnectionSession(session, path)) {
      return Future.value(false);
    }
    // Cancel pending approvals and bridge requests before changing the
    // association. The normal mutation path persists it and schedules sync.
    ++_browserRevision;
    notifyListeners();
    if (busy || !_ownsBrowserConnectionSession(session, path)) {
      return Future.value(false);
    }
    return mutate('browser_connection_remove', {'id': id});
  }

  Future<void> setCloseToTray(bool enabled) {
    if (_disposed) return Future<void>.value();
    final changed = closeToTray != enabled;
    closeToTray = enabled;
    final write = _desktopWindowWrites.then((_) async {
      await preferences?.setBool('closeToTray', enabled);
    });
    _desktopWindowWrites = write.catchError((Object _) {});
    if (changed) notifyListeners();
    return write;
  }

  static int _normalizeUiScale(int value) =>
      (value.clamp(75, 150) / 5).round() * 5;

  Future<void> setDesktopUiScale(int percent) async {
    final normalized = _normalizeUiScale(percent);
    if (desktopUiScalePercent == normalized) return;
    desktopUiScalePercent = normalized;
    notifyListeners();
    await preferences?.setInt('desktopUiScalePercent', normalized);
  }

  Future<void> setEntryColumnLayout(EntryColumnLayout layout) {
    if (_disposed) return Future<void>.value();
    _entryColumnLayout = layout;
    final encoded = jsonEncode(layout.toJson());
    // Capture this update before notifying/waiting. Serial writes prevent an
    // older resize or reorder from overwriting a more recent preference.
    final write = _entryColumnWrites.then((_) async {
      await preferences?.setString('desktopEntryColumns', encoded);
    });
    // Keep the queue usable after a failed write; its caller still sees failure.
    _entryColumnWrites = write.catchError((Object _) {});
    notifyListeners();
    return write;
  }

  static double _paneSize(
    double value,
    double min,
    double max,
    double fallback,
  ) => value.isFinite ? value.clamp(min, max) : fallback;

  Future<void> setDesktopPaneSizes({
    double? treeWidth,
    double? propertiesHeight,
  }) async {
    if (treeWidth != null) {
      desktopTreeWidth = _paneSize(treeWidth, 140, 480, 220);
      await preferences?.setDouble('desktopTreeWidth', desktopTreeWidth);
    }
    if (propertiesHeight != null) {
      desktopPropertiesHeight = _paneSize(propertiesHeight, 100, 1200, 210);
      await preferences?.setDouble(
        'desktopPropertiesHeight',
        desktopPropertiesHeight,
      );
    }
    touch();
    if (!_disposed) notifyListeners();
  }

  String _autofillOfferKey(String path) => 'autofillOffered:${_unlockId(path)}';

  bool get shouldOfferAutofill {
    final path = vault?.path;
    return path != null &&
        preferences != null &&
        !autofill &&
        autofillInfo['available'] == true &&
        biometric['available'] == true &&
        preferences!.getBool(_autofillOfferKey(path)) != true;
  }

  Future<void> dismissAutofillOffer(String path) async {
    await preferences?.setBool(_autofillOfferKey(path), true);
  }

  Future<void> publishAutofill() async {
    if (vault == null) return;
    final result = await platform.invoke<bool>('publishAutofill', {
      'entries': vault!.entries
          .map(
            (e) => {
              'id': e.id,
              'title': e.title,
              'username': e.username,
              'password': e.password,
              'url': e.url,
            },
          )
          .toList(),
    });
    if (result != true) {
      throw const CoreException(
        'Autofill is unavailable or protected storage could not be updated.',
      );
    }
  }

  Future<void> setAutofillEnabled(bool enabled) async {
    // Capture the association before authentication or OS navigation can lock
    // the vault. The protected provider snapshot intentionally survives lock.
    final publishedPath = vault?.path;
    if (enabled) {
      if (publishedPath == null) {
        throw const CoreException('Unlock a vault before enabling autofill.');
      }
      await publishAutofill();
      await preferences?.setString('autofillVault', publishedPath);
      await dismissAutofillOffer(publishedPath);
    } else {
      if (await platform.invoke<bool>('clearAutofill') != true) {
        throw const CoreException(
          'The protected autofill copy could not be cleared.',
        );
      }
      await preferences?.remove('autofillVault');
    }
    await preferences?.setBool('autofill', enabled);
    autofill = enabled && vault?.path == publishedPath;
    if (!_disposed) notifyListeners();
  }

  void dismissSyncNotice() {
    syncNotice = null;
    if (!_disposed) notifyListeners();
  }

  void _cancelAutomaticSync() {
    ++_syncGeneration;
    _automaticSyncTimer?.cancel();
    _automaticSyncTimer = null;
    _pendingSync = null;
    _pendingSyncAfterSave = false;
    syncNotice = null;
  }

  Future<bool> _afterUnlock(
    Future<bool> operation, {
    required String path,
    required int epoch,
    bool enabled = true,
  }) => operation.then((ok) {
    if (ok && enabled && epoch == _epoch && vault?.path == path) {
      _requestAutomaticSync(afterSave: false);
    }
    return ok;
  });

  /// Called only after a local write has completed successfully, including
  /// browser writes which save atomically inside the core.
  void notifyLocalSave({int? session, String? path}) {
    if ((session != null && session != _epoch) ||
        (path != null && path != vault?.path)) {
      return;
    }
    _requestAutomaticSync(afterSave: true);
  }

  _SftpSyncContext? _captureSyncContext() {
    if (_disposed || _locking || needsRecovery || vault == null) return null;
    return _SftpSyncContext(
      epoch: _epoch,
      path: vault!.path,
      generation: _syncGeneration,
      binding: sftpVaultPath,
      config: Map<String, dynamic>.from(sftp),
    );
  }

  bool _ownsSyncContext(_SftpSyncContext context) =>
      !_disposed &&
      !_locking &&
      !needsRecovery &&
      context.epoch == _epoch &&
      context.path == vault?.path &&
      context.path == lastPath &&
      context.generation == _syncGeneration &&
      context.binding == sftpVaultPath &&
      mapEquals(context.config, sftp);

  void _requestAutomaticSync({required bool afterSave}) {
    if ((afterSave ? !syncAfterSave : !syncOnUnlock) || !hasSftpConnection) {
      return;
    }
    final context = _captureSyncContext();
    if (context == null) return;
    // An in-flight check already covers an unlock or repeated scheduling.
    if (_activeSyncContext != null && _ownsSyncContext(_activeSyncContext!)) {
      return;
    }
    _pendingSync = context;
    _pendingSyncAfterSave = afterSave || _pendingSyncAfterSave;
    _schedulePendingSync();
  }

  void _schedulePendingSync() {
    if (_disposed || _pendingSync == null) return;
    _automaticSyncTimer?.cancel();
    _automaticSyncTimer = Timer(automaticSyncDelay, _drainAutomaticSync);
  }

  void _drainAutomaticSync() {
    _automaticSyncTimer = null;
    final context = _pendingSync;
    if (context == null) return;
    if (!_ownsSyncContext(context) ||
        (_pendingSyncAfterSave ? !syncAfterSave : !syncOnUnlock)) {
      _pendingSync = null;
      _pendingSyncAfterSave = false;
      return;
    }
    // run() schedules this pending request when the ordinary action finishes.
    if (busy || _syncFuture != null) return;
    final afterSave = _pendingSyncAfterSave;
    _pendingSync = null;
    _pendingSyncAfterSave = false;
    final pin = context.config['host_key_sha256']?.toString().trim() ?? '';
    final password = context.config['password']?.toString() ?? '';
    String? reason;
    if (pin.isEmpty) {
      reason = 'Verify and trust the server fingerprint in Settings → Sync.';
    } else if (SftpAuthMethod.fromConfig(context.config) ==
            SftpAuthMethod.password &&
        password.isEmpty) {
      reason =
          'Enter the SFTP password in Settings → Sync for this session, '
          'or set up an SSH key for automatic sync.';
    }
    if (reason != null) {
      syncState = 'SFTP setup needed';
      syncNotice = '${afterSave ? 'Changes saved locally. ' : ''}$reason';
      notifyListeners();
      return;
    }
    unawaited(
      _synchronize(automatic: true, context: context, afterSave: afterSave),
    );
  }

  Future<void> _shieldStaleSync(_SftpSyncContext context) async {
    // Rust may have replaced the encrypted cache and its open model before a
    // Dart callback notices a changed binding. Shield that session rather than
    // showing a snapshot which no longer matches the core. Lock/dispose already
    // revoke the original session and must never lock a newer one.
    if (!_disposed && context.epoch == _epoch && vault != null && !_locking) {
      await lock();
    }
  }

  Future<bool> synchronize() => _synchronize(automatic: false);

  Future<bool> _synchronize({
    required bool automatic,
    _SftpSyncContext? context,
    bool afterSave = false,
  }) {
    if (_disposed || _locking || needsRecovery) return Future.value(false);
    if (_syncFuture != null) return _syncFuture!;
    if (busy) return Future.value(false);
    final captured = context ?? _captureSyncContext();
    _automaticSyncTimer?.cancel();
    _pendingSync = null;
    _pendingSyncAfterSave = false;
    _activeSyncContext = captured;
    String? failure;
    var syncStarted = false;
    final operation = run(() async {
      try {
        if (captured == null) {
          throw const CoreException('Open your local encrypted cache first.');
        }
        if (!_ownsSyncContext(captured)) return;
        if (!hasSftpConnection) {
          throw const CoreException(
            'This vault is stored locally. Set up SFTP in Settings → Sync to sync it.',
          );
        }
        if ((captured.config['host_key_sha256']?.toString().trim() ?? '')
            .isEmpty) {
          throw const CoreException(
            'Verify and trust the server fingerprint in Settings → Sync first.',
          );
        }
        busyMessage = automatic && !afterSave
            ? 'Checking for newer changes on SFTP…'
            : 'Syncing vault with SFTP…';
        notifyListeners();
        final saved = await core.call('save', {'for_sync': true});
        if (!_ownsSyncContext(captured)) return;
        final resolved = await resolveSftpConfig(captured.config);
        dynamic result;
        try {
          if (!_ownsSyncContext(captured)) return;
          syncStarted = true;
          result = await core.call('sync', {
            'config': resolved,
            'cache_path': captured.path,
            if (saved is Map && saved['session_id'] != null)
              'session_id': saved['session_id'],
          });
        } finally {
          resolved.clear();
        }
        if (!_ownsSyncContext(captured)) {
          await _shieldStaleSync(captured);
          return;
        }
        // Keep ongoing fills bound to the same snapshot if SFTP didn't
        // change its contents. A download must invalidate old approvals.
        if (result['state'] != 'unchanged' && result['state'] != 'uploaded') {
          final data = result['vault'] is Map
              ? result['vault']
              : await core.call('list');
          if (!_ownsSyncContext(captured)) {
            await _shieldStaleSync(captured);
            return;
          }
          await accept(data, epoch: captured.epoch);
          if (!_ownsSyncContext(captured)) {
            await _shieldStaleSync(captured);
            return;
          }
        }
        syncState = switch (result['state']?.toString()) {
          'downloaded' => 'Updated from SFTP',
          'uploaded' => 'Changes sent to SFTP',
          'unchanged' => 'Up to date',
          _ => 'Synced with SFTP',
        };
        syncNotice = result['backup_warning']?.toString();
      } catch (e) {
        failure = e is PlatformException ? (e.message ?? e.code) : e.toString();
        // A superseded network result must not replace another vault's status.
        if (captured != null && !_ownsSyncContext(captured)) {
          if (syncStarted) await _shieldStaleSync(captured);
          return;
        }
        rethrow;
      }
    }, reportError: !automatic);
    final future = operation
        .then((ok) {
          if (!ok && captured != null && _ownsSyncContext(captured)) {
            syncState = 'SFTP sync needs attention';
            syncNotice =
                '${afterSave ? 'Changes saved locally. ' : 'Vault is open locally. '}'
                'SFTP sync could not finish: ${failure ?? 'Try again.'}';
            if (!_disposed) notifyListeners();
          }
          return ok;
        })
        .whenComplete(() {
          _syncFuture = null;
          _activeSyncContext = null;
          _schedulePendingSync();
        });
    _syncFuture = future;
    return future;
  }

  @override
  void dispose() {
    _cancelAutomaticSync();
    _disposed = true;
    for (final ticket in _preparedFingerprints.toList()) {
      discardFingerprintPreparation(ticket);
    }
    ++_operationRevision;
    _cancelNativeBiometric();
    _idleTimer?.cancel();
    _clipboardTimer?.cancel();
    core.dispose();
    super.dispose();
  }
}

class _SftpSyncContext {
  _SftpSyncContext({
    required this.epoch,
    required this.path,
    required this.generation,
    required this.binding,
    required this.config,
  });
  final int epoch;
  final String path;
  final int generation;
  final String? binding;
  final Map<String, dynamic> config;
}
