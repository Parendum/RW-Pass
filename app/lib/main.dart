import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show LicenseRegistry, LicenseEntryWithLineBreaks, defaultTargetPlatform;
import 'package:flutter/services.dart' show rootBundle;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'core_bridge.dart';
import 'models.dart';
import 'mcp_service.dart';
import 'mcp_auto_type.dart';
import 'mcp_settings.dart';
import 'mac_file_access.dart';
import 'vault_icon.dart';
import 'vault_controller.dart';
import 'ios_autofill_offer.dart';
import 'ios_vault_paths.dart';
import 'browser_bridge.dart';
import 'desktop_window_service.dart';
import 'saved_biometric_unlock_dialog.dart';
import 'desktop_scale.dart';
import 'desktop_vault.dart';
import 'entry_count_badge.dart';
import 'password_generator.dart';
import 'password_text_style.dart';
import 'otp_widgets.dart';
import 'sftp_auth.dart';
import 'managed_sftp_key.dart';
import 'browser_extension.dart';
import 'official_browser_service.dart';
import 'browser_approval_dialog.dart';
import 'browser_connections.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await MacFileAccess.initialize();
  LicenseRegistry.addLicense(() async* {
    final notice = await rootBundle.loadString(
      'assets/licenses/RUST-GENERATOR.txt',
    );
    yield LicenseEntryWithLineBreaks(['EFF wordlist', 'zxcvbn-c'], notice);
  });
  runApp(const RWPassApp());
}

const ink = Color(0xFF152E32);
const teal = Color(0xFF12796D);
const canvas = Color(0xFFF5F7F5);
const muted = Color(0xFF667976);

class RWPassApp extends StatefulWidget {
  const RWPassApp({super.key, this.controller});
  final VaultController? controller;
  @override
  State<RWPassApp> createState() => _RWPassAppState();
}

class _RWPassAppState extends State<RWPassApp> {
  late final VaultController controller =
      widget.controller ?? VaultController(core: NativeVaultCore());

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'RW Pass',
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: teal, surface: Colors.white),
      scaffoldBackgroundColor: canvas,
      fontFamily: Platform.isIOS || Platform.isMacOS ? '.SF Pro Text' : null,
      textTheme: const TextTheme(
        headlineLarge: TextStyle(
          fontSize: 38,
          fontWeight: FontWeight.w700,
          letterSpacing: -1.5,
          color: ink,
        ),
        headlineMedium: TextStyle(
          fontSize: 28,
          fontWeight: FontWeight.w700,
          letterSpacing: -.8,
          color: ink,
        ),
        titleLarge: TextStyle(
          fontSize: 21,
          fontWeight: FontWeight.w600,
          color: ink,
        ),
        bodyLarge: TextStyle(fontSize: 16, color: ink),
        bodyMedium: TextStyle(fontSize: 14, color: ink),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xFFF5F7F5),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 16,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: Color(0xFFE5EBE7),
        thickness: 1,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: canvas,
        surfaceTintColor: Colors.transparent,
        foregroundColor: ink,
      ),
    ),
    builder: (context, child) => ListenableBuilder(
      listenable: controller,
      child: child,
      builder: (context, child) => DesktopScale(
        scale: controller.desktopUiScalePercent / 100,
        enabled: supportsDesktopScale,
        child: child!,
      ),
    ),
    home: VaultHome(controller: controller),
  );
}

class VaultHome extends StatefulWidget {
  const VaultHome({super.key, this.controller, this.browserBridge});
  final VaultController? controller;
  final BrowserBridge? browserBridge;
  @override
  State<VaultHome> createState() => _VaultHomeState();
}

class _VaultHomeState extends State<VaultHome> with WidgetsBindingObserver {
  late final VaultController c;
  late final BrowserBridge browser;
  late final McpService mcp;
  late final TextEditingController search;
  late final OfficialBrowserService officialBrowser;
  Object? _browserBinding;
  Future<void> _browserLifecycle = Future<void>.value();
  bool _wasUnlocked = false;
  bool _openingVault = false;
  bool _quitting = false;
  bool? _desktopCloseToTray;
  late final DesktopWindowService desktopWindow;
  @override
  void initState() {
    super.initState();
    c = widget.controller ?? VaultController(core: NativeVaultCore());
    search = TextEditingController(text: c.query);
    browser = widget.browserBridge ?? BrowserBridge();
    officialBrowser = OfficialBrowserService(c, onWriteFailure: _message);
    desktopWindow = DesktopWindowService(
      onLock: c.lock,
      onQuit: _quit,
      onBackgrounded: () async {
        if (c.backgroundLock) await c.lock();
      },
    );
    mcp = McpService(c, (name, cancelled) async {
      final vault = c.vault;
      if (vault == null || _quitting) return false;
      var expired = false;
      unawaited(
        cancelled.then((_) {
          expired = true;
        }),
      );
      await desktopWindow.show();
      if (!mounted || expired || _quitting || c.vault != vault) return false;
      return confirmMcp(
        context,
        vault,
        name,
        cancelled,
        autoType: mcp.autoTypeEnabled,
      );
    });
    c.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
    unawaited(c.initialize().then((_) => mcp.restore()));
  }

  void _changed() {
    if (!mounted) return;
    if (search.text != c.query) search.text = c.query;
    if (_desktopCloseToTray != c.closeToTray) {
      _desktopCloseToTray = c.closeToTray;
      unawaited(desktopWindow.configure(closeToTray: c.closeToTray));
    }
    if (_wasUnlocked && c.vault == null) {
      browser.stop();
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
    _wasUnlocked = c.vault != null;
    final binding = (
      c.vault?.path,
      c.sessionRevision,
      c.browserRevision,
      c.browserEnabled,
      c.browserExtension,
    );
    if (_browserBinding != binding) {
      _browserBinding = binding;
      final stopped = browser.stop(); // Cancels clients immediately.
      _browserLifecycle = _browserLifecycle
          .catchError((Object _) {})
          .then((_) async {
            await stopped;
            if (Platform.isMacOS &&
                mounted &&
                _browserBinding == binding &&
                (!c.browserEnabled || !c.browserExtension.allowsKeePassxc)) {
              await desktopWindow.configureSafari(enabled: false);
            }
            if (!mounted ||
                _browserBinding != binding ||
                _quitting ||
                !c.browserEnabled) {
              return;
            }
            await browser.start(
              onFill: _approveBrowser,
              onUnlockRequested: _requestBrowserUnlock,
              onKeePassxc: (request, association) => officialBrowser.handle(
                request,
                association: association,
                approve: (approval) async {
                  await desktopWindow.show();
                  if (!mounted || !approval.active.value) return null;
                  return showBrowserApprovalDialog(context, approval);
                },
              ),
              extension: c.browserExtension,
            );
            if (!mounted || _browserBinding != binding) {
              await browser.stop();
            } else if (Platform.isMacOS && c.browserExtension.allowsKeePassxc) {
              if (!await desktopWindow.configureSafari(enabled: true) &&
                  mounted) {
                _message(
                  'Safari bridge unavailable. Check the signed macOS app and app group.',
                );
              }
            }
          })
          .catchError((Object error) {
            if (mounted && _browserBinding == binding) {
              _message('Browser connection unavailable: $error');
            }
          });
    }
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(c.refreshUnlockSecretPresence());
    }
    // macOS Flutter "hidden" includes a visible window covered by another app.
    // Its native backgrounded event reports actual hide/minimize/session loss.
    if (defaultTargetPlatform != TargetPlatform.macOS &&
        c.backgroundLock &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      c.lock();
    }
  }

  @override
  void dispose() {
    browser.stop();
    mcp.dispose();
    officialBrowser.dispose();
    desktopWindow.dispose();
    WidgetsBinding.instance.removeObserver(this);
    c.removeListener(_changed);
    if (widget.controller == null) c.dispose();
    search.dispose();
    super.dispose();
  }

  Future<void> _requestBrowserUnlock() async {
    if (!mounted || _quitting || c.vault != null || !c.browserEnabled) return;
    final revision = c.browserRevision;
    final session = c.sessionRevision;
    await desktopWindow.show();
    if (!mounted ||
        _quitting ||
        !c.browserEnabled ||
        c.browserRevision != revision ||
        c.sessionRevision != session ||
        c.vault != null ||
        c.busy ||
        c.needsRecovery ||
        _openingVault ||
        c.lastPath.isEmpty ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    // Return the locked response immediately. The extension observes the later
    // unlocked notification; no browser request holds the password dialog open.
    unawaited(_openVault(path: c.lastPath));
  }

  Future<void> _quit() async {
    if (!mounted || _quitting) return;
    _quitting = true;
    try {
      await desktopWindow.show();
      if (!mounted) return;
      if (c.busy) {
        _message('Wait for the current vault operation before quitting.');
        _browserBinding = null;
        return;
      }
      // lock() saves dirty data, falling back to an encrypted recovery copy.
      // Failed recovery keeps the process alive so changes cannot be lost.
      await c.lock();
      if (c.needsRecovery) {
        _message(c.error ?? 'Save an encrypted recovery copy before quitting.');
        _browserBinding = null;
        return;
      }
      await browser.stop();
      if (!await desktopWindow.quit()) {
        _message('Could not quit RW Pass. Try again from the window menu.');
        _browserBinding = null;
      }
    } finally {
      _quitting = false;
      if (mounted && _browserBinding == null) _changed();
    }
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _result(Future<bool> action, [String? success]) async {
    final revision = c.operationRevision;
    final ok = await action;
    if (!mounted || revision != c.operationRevision) return;
    if (c.error != null) {
      _message(c.error!);
    } else if (ok && success != null) {
      _message(success);
    }
  }

  Future<void> _copy(String value) async {
    await c.copy(value);
    _message('Copied. Clipboard clears in 30 seconds.');
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => c.touch(),
    child: Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            c.vault == null ? _welcome() : _vault(),
            if (c.vault != null && !c.busy && c.syncNotice != null)
              Positioned(
                left: 16,
                right: 16,
                bottom: 28,
                child: Material(
                  key: const ValueKey('sync-notice'),
                  color: const Color(0xFFE5F1EC),
                  elevation: 4,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.syncNotice!,
                          style: const TextStyle(color: ink, fontSize: 13),
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton(
                              onPressed: () => _result(c.synchronize()),
                              child: const Text('Retry sync'),
                            ),
                            TextButton(
                              onPressed: () =>
                                  _settings(initialPage: _SettingsPage.sync),
                              child: const Text('Sync settings'),
                            ),
                            TextButton(
                              onPressed: c.dismissSyncNotice,
                              child: const Text('Dismiss'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (c.busy)
              const Align(
                alignment: Alignment.topCenter,
                child: LinearProgressIndicator(minHeight: 3),
              ),
            if (c.busy && c.busyMessage != null)
              Positioned(
                left: 16,
                right: 16,
                bottom: 16,
                child: Material(
                  color: const Color(0xFFE5F1EC),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            c.busyMessage!,
                            style: const TextStyle(color: ink, fontSize: 13),
                          ),
                        ),
                        if (c.biometricSetupPending)
                          TextButton(
                            onPressed: c.cancelBiometricSetup,
                            child: const Text('Cancel setup'),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  Widget _brand({bool light = false}) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Image.asset(
        'assets/branding/vault-core.png',
        width: 38,
        height: 38,
        excludeFromSemantics: true,
      ),
      const SizedBox(width: 11),
      Text(
        'RW Pass',
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 21,
          letterSpacing: -.5,
          color: light ? Colors.white : ink,
        ),
      ),
    ],
  );

  Widget _welcome() => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 900;
      final desktop = supportsDesktopScale;
      final compact = desktop && box.maxHeight < 700;
      final horizontalPadding = wide ? 56.0 : 28.0;
      final content = Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: horizontalPadding,
            vertical: compact ? 16 : horizontalPadding,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!wide) ...[_brand(), SizedBox(height: compact ? 16 : 56)],
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE6F0E9),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.lock_outline_rounded, size: 14, color: teal),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'YOUR VAULT. YOUR CONTROL.',
                          style: TextStyle(
                            color: teal,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.3,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: compact ? 12 : 22),
                Text(
                  c.lastPath.isEmpty
                      ? 'A safer home for\nyour passwords.'
                      : 'Welcome back.\nYour vault is ready.',
                  style: Theme.of(context).textTheme.headlineLarge,
                ),
                SizedBox(height: compact ? 12 : 16),
                const Text(
                  'Private by design. Keep your passwords in an encrypted KeePass database, wherever you choose.',
                  style: TextStyle(color: muted, fontSize: 16, height: 1.6),
                ),
                SizedBox(height: compact ? 16 : 32),
                if (c.lastPath.isNotEmpty) ...[
                  Card(
                    elevation: 0,
                    margin: EdgeInsets.zero,
                    color: Colors.white,
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 8,
                      ),
                      leading: const Icon(
                        Icons.inventory_2_outlined,
                        color: teal,
                      ),
                      title: Text(
                        c.lastPath.split(Platform.pathSeparator).last,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: const Text('Last opened vault'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: c.busy ? null : () => _openVault(path: c.lastPath),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (c.canBiometricUnlock) ...[
                    OutlinedButton.icon(
                      onPressed: c.busy
                          ? null
                          : () => _openVault(path: c.lastPath),
                      icon: const Icon(Icons.fingerprint),
                      label: Text(
                        'Unlock with ${c.biometric['label'] ?? 'biometrics'}',
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                ],
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: c.busy ? null : () => _openVault(create: true),
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('Create a new vault'),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.all(18),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: c.busy ? null : () => _openVault(),
                    icon: const Icon(Icons.folder_open_rounded),
                    label: const Text('Open or import a .kdbx file'),
                  ),
                ),
                SizedBox(height: compact ? 16 : 28),
                const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.verified_user_outlined, size: 17, color: muted),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'No account required. No passwords stored in plaintext. Uses the open KDBX 3/4 database format.',
                        style: TextStyle(
                          color: muted,
                          fontSize: 12,
                          height: 1.6,
                        ),
                      ),
                    ),
                  ],
                ),
                if (c.needsRecovery)
                  FilledButton.icon(
                    onPressed: _saveCopy,
                    icon: const Icon(Icons.save_as_outlined),
                    label: const Text('Save encrypted recovery copy'),
                  ),
                if (c.error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: Text(
                      c.error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                  ),
                if (!desktop) ...[
                  const SizedBox(height: 24),
                  TextButton.icon(
                    onPressed: _settings,
                    icon: const Icon(Icons.tune_rounded, size: 18),
                    label: const Text('Settings'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
      final form = desktop
          ? Column(
              children: [
                Expanded(child: content),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPadding,
                    4,
                    horizontalPadding,
                    compact ? 12 : 24,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: SizedBox(
                        width: double.infinity,
                        child: Wrap(
                          spacing: 8,
                          children: [
                            TextButton.icon(
                              onPressed: _settings,
                              icon: const Icon(Icons.tune_rounded, size: 18),
                              label: const Text('Settings'),
                            ),
                            TextButton.icon(
                              onPressed: _quit,
                              icon: const Icon(Icons.exit_to_app, size: 18),
                              label: const Text('Quit RW Pass'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            )
          : content;
      if (!wide) return form;
      return Row(
        children: [
          Expanded(
            flex: 5,
            child: Container(
              color: ink,
              padding: const EdgeInsets.all(48),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _brand(light: true),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, illustrationBox) => SingleChildScrollView(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: illustrationBox.maxHeight,
                          ),
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Image.asset(
                                  'assets/branding/vault-core.png',
                                  width: 172,
                                  height: 172,
                                  excludeFromSemantics: true,
                                ),
                                const SizedBox(height: 44),
                                const Text(
                                  'Small app.\nStrong boundaries.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 34,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: -1,
                                    height: 1.2,
                                  ),
                                ),
                                const SizedBox(height: 18),
                                const Text(
                                  'Local first. End-to-end encrypted.\nMade to stay with you.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Color(0xFFA5C0B6),
                                    height: 1.7,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const Text(
                    'BUILT ON THE OPEN KEEPASS FORMAT',
                    style: TextStyle(
                      color: Color(0xFFA5C0B6),
                      fontSize: 10,
                      letterSpacing: 1.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(flex: 6, child: form),
        ],
      );
    },
  );

  Future<void> _openVault({bool create = false, String? path}) async {
    if (_openingVault || _quitting) return;
    _openingVault = true;
    try {
      final previous = c.vault?.path;
      await _showOpenVault(create: create, path: path);
      if (mounted &&
          !_quitting &&
          defaultTargetPlatform == TargetPlatform.iOS &&
          c.vault != null &&
          previous != c.vault!.path) {
        await offerIosAutofill(context, c);
      }
    } finally {
      _openingVault = false;
    }
  }

  Future<void> _showOpenVault({bool create = false, String? path}) async {
    var chosen = path;
    if (chosen == null && !create) {
      final selection = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['kdbx'],
        dialogTitle: 'Open an encrypted KeePass database',
      );
      chosen = selection?.files.single.path;
      if (chosen == null || !mounted) return;
      if (Platform.isAndroid || Platform.isIOS) {
        final directory = await vaultDocumentsDirectory();
        final copyPath =
            '${directory.path}/Imported-${DateTime.now().microsecondsSinceEpoch}.kdbx';
        await File(chosen).copy(copyPath);
        chosen = copyPath;
        _message(
          'Imported an encrypted local copy. Your original file stays at its source.',
        );
      }
    }
    if (create) {
      if (Platform.isAndroid || Platform.isIOS) {
        final directory = await vaultDocumentsDirectory();
        chosen =
            '${directory.path}/Vault-${DateTime.now().millisecondsSinceEpoch}.kdbx';
      } else {
        chosen = await FilePicker.platform.saveFile(
          dialogTitle: 'Create your encrypted vault',
          fileName: 'My vault.kdbx',
          type: FileType.custom,
          allowedExtensions: ['kdbx'],
        );
        if (chosen == null) return;
        if (!chosen.toLowerCase().endsWith('.kdbx')) chosen = '$chosen.kdbx';
      }
    }
    if (!mounted || chosen == null) return;
    if (!await MacFileAccess.authorize(chosen, folder: true)) {
      if (mounted) _message('Select the vault folder to allow safe saves.');
      return;
    }
    if (create && await File(chosen).exists()) {
      _message(
        'Choose a new filename. Existing vaults are never overwritten when creating a vault.',
      );
      return;
    }
    if (!mounted) return;
    final metadataSession = c.sessionRevision;
    Future<bool?> savedKeyPresence() async {
      final present = await c.unlockSecretPresenceFor(chosen!);
      return present ??
          (chosen == c.lastPath && c.hasSavedUnlockSecret ? true : null);
    }

    var savedUnlockKey = create ? false : await savedKeyPresence();
    if (!mounted || c.sessionRevision != metadataSession || _quitting) return;
    final biometricLabel = Platform.isLinux
        ? 'Fingerprint'
        : c.biometric['label']?.toString() ?? 'Biometric unlock';
    bool savedKeyPermitted() =>
        savedUnlockKey == true &&
        c.biometric['available'] == true &&
        (c.biometric['weak'] != true || c.allowWeak);
    var canUseSavedKey = savedKeyPermitted();
    if (canUseSavedKey) {
      final result = await showSavedBiometricUnlockDialog(
        context,
        controller: c,
        vaultPath: chosen,
        label: biometricLabel,
      );
      if (!mounted ||
          result != SavedBiometricUnlockResult.password ||
          _quitting) {
        return;
      }
      // A failed read can report external key deletion. Recheck before showing
      // the password fallback so its alternative never offers a missing key.
      final fallbackSession = c.sessionRevision;
      savedUnlockKey = await savedKeyPresence();
      if (!mounted || c.sessionRevision != fallbackSession || _quitting) return;
      canUseSavedKey = savedKeyPermitted();
    }
    final password = TextEditingController();
    final confirm = TextEditingController();
    final name = TextEditingController(text: 'My vault');
    bool reveal = false;
    bool remember = false;
    String? fingerprintAuthorization;
    String? keyFilePath = c.preferences?.getString('keyFile:$chosen');
    if (keyFilePath != null && !await MacFileAccess.authorize(keyFilePath)) {
      if (!mounted) return;
      _message('Select your key file again to renew access.');
      keyFilePath = null;
    }
    if (!mounted) return;
    String? validation;
    final unlockRoute = DialogRoute<Map<String, dynamic>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(create ? 'Create your vault' : 'Unlock your vault'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    chosen!.split(Platform.pathSeparator).last,
                    style: const TextStyle(color: muted),
                  ),
                  const SizedBox(height: 20),
                  if (canUseSavedKey) ...[
                    OutlinedButton.icon(
                      key: const ValueKey('use-saved-biometric'),
                      onPressed: () {
                        FocusScope.of(context).unfocus();
                        Navigator.pop(context, {'retryFingerprint': true});
                      },
                      icon: const Icon(Icons.fingerprint),
                      label: Text(
                        'Unlock with ${biometricLabel == 'Fingerprint' ? 'fingerprint' : biometricLabel}',
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (create) ...[
                    TextField(
                      controller: name,
                      decoration: const InputDecoration(
                        labelText: 'Vault name',
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                  TextField(
                    controller: password,
                    autofocus: true,
                    style: passwordTextStyle,
                    obscureText: !reveal,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: 'Master password',
                      suffixIcon: IconButton(
                        tooltip: reveal ? 'Hide password' : 'Show password',
                        onPressed: () => update(() => reveal = !reveal),
                        icon: Icon(
                          reveal
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                        ),
                      ),
                    ),
                  ),
                  if (create) ...[
                    const SizedBox(height: 14),
                    TextField(
                      controller: confirm,
                      style: passwordTextStyle,
                      obscureText: true,
                      enableSuggestions: false,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'Confirm master password',
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Use a long, unique passphrase. Your master password cannot be recovered.',
                      style: TextStyle(color: muted, fontSize: 12, height: 1.5),
                    ),
                  ],
                  const SizedBox(height: 14),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(
                      Icons.insert_drive_file_outlined,
                      color: teal,
                    ),
                    title: Text(
                      keyFilePath == null
                          ? 'Add a key file · optional'
                          : 'Key file selected',
                      style: const TextStyle(fontSize: 13),
                    ),
                    subtitle: keyFilePath == null
                        ? const Text(
                            'Required only if your vault uses one.',
                            style: TextStyle(fontSize: 11),
                          )
                        : Text(
                            keyFilePath!.split(Platform.pathSeparator).last,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                    trailing: keyFilePath == null
                        ? const Icon(Icons.chevron_right)
                        : IconButton(
                            tooltip: 'Remove key file',
                            onPressed: () => update(() => keyFilePath = null),
                            icon: const Icon(Icons.close, size: 18),
                          ),
                    onTap: () async {
                      final selected = await FilePicker.platform.pickFiles(
                        dialogTitle: 'Choose an existing KeePass key file',
                      );
                      String? selectedPath = selected?.files.single.path;
                      if (selectedPath == null || !context.mounted) return;
                      if (!await MacFileAccess.authorize(selectedPath)) {
                        if (mounted) {
                          _message('Could not retain access to this key file.');
                        }
                        return;
                      }
                      if (Platform.isAndroid || Platform.isIOS) {
                        final directory = await vaultDocumentsDirectory();
                        final durablePath =
                            '${directory.path}/Key-${DateTime.now().microsecondsSinceEpoch}.keyx';
                        await File(selectedPath).copy(durablePath);
                        selectedPath = durablePath;
                      }
                      if (context.mounted) {
                        update(() => keyFilePath = selectedPath);
                      }
                    },
                  ),
                  if (keyFilePath != null && create)
                    const Text(
                      'Keep a separate backup of your key file. Both it and your master password are needed to unlock this vault.',
                      style: TextStyle(color: muted, fontSize: 11, height: 1.5),
                    ),
                  if (savedUnlockKey == false &&
                      c.biometric['available'] == true &&
                      (c.biometric['weak'] != true || c.allowWeak))
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: remember,
                      onChanged: (value) async {
                        if (value != true) {
                          if (fingerprintAuthorization != null) {
                            c.discardFingerprintPreparation(
                              fingerprintAuthorization!,
                            );
                          }
                          update(() {
                            remember = false;
                            fingerprintAuthorization = null;
                          });
                          return;
                        }
                        if (!c.supportsFingerprintPreparation) {
                          update(() => remember = true);
                          return;
                        }
                        final authorization = await showDialog<String>(
                          context: context,
                          barrierDismissible: false,
                          builder: (_) => FingerprintSetupDialog(
                            controller: c,
                            vaultPath: chosen!,
                          ),
                        );
                        if (!context.mounted) {
                          if (authorization != null) {
                            c.discardFingerprintPreparation(authorization);
                          }
                          return;
                        }
                        update(() {
                          fingerprintAuthorization = authorization;
                          remember = authorization != null;
                        });
                      },
                      title: Text(
                        'Enable ${c.biometric['label'] ?? 'biometric'} unlock',
                      ),
                      subtitle: fingerprintAuthorization != null
                          ? const Text(
                              'Fingerprint confirmed. Unlock to finish setup.',
                            )
                          : c.biometric['weak'] == true
                          ? const Text(
                              'Convenience only · weaker device-account protection',
                            )
                          : null,
                    ),
                  if (validation != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        validation!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (password.text.isEmpty && keyFilePath == null) {
                  update(() => validation = 'Enter your master password.');
                  return;
                }
                if (create && password.text.length < 12) {
                  update(
                    () => validation =
                        'Use at least 12 characters for a new master password.',
                  );
                  return;
                }
                if (create && password.text != confirm.text) {
                  update(() => validation = 'The passwords do not match.');
                  return;
                }
                FocusScope.of(context).unfocus();
                Navigator.pop(context, {
                  'password': password.text,
                  'name': name.text.trim(),
                  'remember': remember,
                  'fingerprintAuthorization': fingerprintAuthorization,
                  'keyFilePath': keyFilePath,
                });
              },
              child: Text(create ? 'Create vault' : 'Unlock'),
            ),
          ],
        ),
      ),
    );
    final result = await Navigator.of(
      context,
      rootNavigator: true,
    ).push(unlockRoute);
    await unlockRoute.completed;
    password.clear();
    confirm.clear();
    if (result != null && result['retryFingerprint'] != true) {
      await _result(
        c.unlock(
          chosen,
          result['password'],
          create: create,
          name: result['name'],
          remember: result['remember'],
          fingerprintAuthorization: result['fingerprintAuthorization'],
          keyFilePath: result['keyFilePath'],
        ),
      );
    }
    if (fingerprintAuthorization != null) {
      c.discardFingerprintPreparation(fingerprintAuthorization!);
    }
    password.dispose();
    confirm.dispose();
    name.dispose();
    if (mounted && result?['retryFingerprint'] == true && !_quitting) {
      await _showOpenVault(path: chosen);
    }
  }

  Widget _vault() => LayoutBuilder(
    builder: (context, box) {
      if (box.maxWidth >= 980 ||
          (supportsDesktopScale && box.maxWidth >= 650)) {
        return DesktopVault(
          controller: c,
          search: search,
          onOpen: () => _openVault(),
          onQuit: _quit,
          onNewEntry: () => _editEntry(),
          onEdit: _editEntry,
          onDelete: _deleteEntry,
          onSetupOtp: _setupOtp,
          onShowOtp: _showOtp,
          onCopyOtp: _copyOtp,
          onRemoveOtp: _removeOtp,
          onCopy: _copy,
          onSaveCopy: _saveCopy,
          onGenerator: _generator,
          onSettings: _settings,
          onNewGroup: _newGroup,
          onManageGroup: _manageGroup,
          onSync: () =>
              _result(c.synchronize(), 'Encrypted vault synchronized.'),
        );
      }
      final desktop = box.maxWidth >= 980;
      final compact = box.maxWidth < 650;
      final keyboardOpen = MediaQuery.viewInsetsOf(this.context).bottom > 0;
      if (compact && c.selected != null) return _mobileDetail(c.selected!);
      return Column(
        children: [
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 24,
              vertical: 18,
            ),
            child: Row(
              children: [
                if (compact)
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: _brand(),
                    ),
                  )
                else
                  _brand(),
                SizedBox(width: compact ? 8 : 24),
                if (!compact) ...[
                  Container(
                    width: 1,
                    height: 25,
                    color: const Color(0xFFD8E0DA),
                  ),
                  const SizedBox(width: 24),
                  Flexible(
                    child: Text(
                      c.vault!.name,
                      style: const TextStyle(color: muted),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                const Spacer(),
                if (!compact && c.hasSftpConnection)
                  TextButton.icon(
                    onPressed: c.busy
                        ? null
                        : () => _result(
                            c.synchronize(),
                            'Encrypted vault synchronized.',
                          ),
                    icon: const Icon(Icons.sync_rounded, size: 19),
                    label: Text(c.syncState),
                  ),
                if (!compact && !c.hasSftpConnection)
                  const Tooltip(
                    message: 'Stored on this device',
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.folder_outlined, size: 19, color: muted),
                          SizedBox(width: 8),
                          Text('Local vault', style: TextStyle(color: muted)),
                        ],
                      ),
                    ),
                  ),
                if (!compact)
                  IconButton(
                    tooltip: 'Save an encrypted copy',
                    onPressed: _saveCopy,
                    icon: const Icon(Icons.save_as_outlined),
                  ),
                if (!compact)
                  IconButton(
                    tooltip: 'Password generator',
                    onPressed: _generator,
                    icon: const Icon(Icons.password_rounded),
                  ),
                IconButton(
                  tooltip: 'Settings',
                  onPressed: _settings,
                  icon: const Icon(Icons.tune_rounded),
                ),
                if (compact)
                  PopupMenuButton<String>(
                    tooltip: 'Vault actions',
                    onSelected: (value) {
                      if (value == 'copy') _saveCopy();
                      if (value == 'export') _exportVault();
                      if (value == 'sync') _result(c.synchronize());
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'copy',
                        child: Text('Save encrypted copy'),
                      ),
                      const PopupMenuItem(
                        value: 'export',
                        child: Text('Export encrypted vault'),
                      ),
                      const PopupMenuItem(
                        value: 'sync',
                        child: Text('Synchronize SFTP'),
                      ),
                    ],
                  ),
                IconButton(
                  tooltip: 'Lock vault',
                  onPressed: c.lock,
                  icon: const Icon(Icons.lock_outline_rounded),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: Row(
              children: [
                if (!compact) SizedBox(width: 215, child: _sidebar()),
                if (!compact) const VerticalDivider(width: 1),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 22, 24, 18),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: search,
                                onChanged: c.search,
                                decoration: InputDecoration(
                                  hintText: 'Search your vault',
                                  prefixIcon: const Icon(
                                    Icons.search_rounded,
                                    size: 21,
                                  ),
                                  suffixIcon: search.text.isNotEmpty
                                      ? IconButton(
                                          tooltip: 'Clear search',
                                          onPressed: () {
                                            search.clear();
                                            c.search('');
                                          },
                                          icon: const Icon(
                                            Icons.close,
                                            size: 18,
                                          ),
                                        )
                                      : null,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            FilledButton.icon(
                              onPressed: c.busy ? null : () => _editEntry(),
                              icon: const Icon(Icons.add_rounded, size: 20),
                              label: Text(compact ? 'Add' : 'New entry'),
                            ),
                          ],
                        ),
                      ),
                      if (compact && !keyboardOpen)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                          child: DropdownButtonFormField<String>(
                            value: c.groupId ?? '',
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Group',
                              prefixIcon: Icon(Icons.folder_outlined),
                            ),
                            items: [
                              const DropdownMenuItem(
                                value: '',
                                child: Text('All entries'),
                              ),
                              ...c.vault!.groups.map(
                                (g) => DropdownMenuItem(
                                  value: g.id,
                                  child: Text(g.name),
                                ),
                              ),
                            ],
                            onChanged: (id) {
                              search.clear();
                              c.selectGroup(id == '' ? null : id);
                            },
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 26),
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                _groupName(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFE7ECE7),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '${c.filteredEntries.length}',
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            const Spacer(),
                            if (compact)
                              IconButton(
                                tooltip: 'New group',
                                onPressed: _newGroup,
                                icon: const Icon(
                                  Icons.create_new_folder_outlined,
                                ),
                              ),
                            if (compact && c.groupId != null)
                              PopupMenuButton<String>(
                                tooltip: 'Group actions',
                                onSelected: _manageGroup,
                                itemBuilder: (_) => [
                                  const PopupMenuItem(
                                    value: 'rename',
                                    child: Text('Rename group'),
                                  ),
                                  const PopupMenuItem(
                                    value: 'delete',
                                    child: Text('Delete group'),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (desktop)
                        const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 26,
                            vertical: 9,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                flex: 5,
                                child: Text(
                                  'TITLE',
                                  style: TextStyle(
                                    fontSize: 10,
                                    letterSpacing: 1.2,
                                    color: muted,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 4,
                                child: Text(
                                  'USERNAME',
                                  style: TextStyle(
                                    fontSize: 10,
                                    letterSpacing: 1.2,
                                    color: muted,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      Expanded(
                        child: c.filteredEntries.isEmpty
                            ? _empty()
                            : ListView.separated(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                itemCount: c.filteredEntries.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 3),
                                itemBuilder: (context, index) => _entryRow(
                                  c.filteredEntries[index],
                                  desktop,
                                ),
                              ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(20),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.lock_outline,
                              size: 13,
                              color: teal,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                'Encrypted locally · ${c.vault!.entries.length} entries',
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                            if (!compact)
                              Text(
                                'Auto-lock ${c.lockMinutes} min',
                                style: const TextStyle(
                                  color: muted,
                                  fontSize: 11,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (desktop) ...[
                  const VerticalDivider(width: 1),
                  SizedBox(
                    width: 340,
                    child: c.selected == null
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(30),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.touch_app_outlined,
                                    color: Color(0xFFA7B7AC),
                                    size: 40,
                                  ),
                                  SizedBox(height: 18),
                                  Text(
                                    'Select an entry',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: muted,
                                    ),
                                  ),
                                  SizedBox(height: 8),
                                  Text(
                                    'View details and copy your credentials.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: muted,
                                      fontSize: 12,
                                      height: 1.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : _detail(c.selected!),
                  ),
                ],
              ],
            ),
          ),
        ],
      );
    },
  );

  String _groupName() {
    if (c.query.isNotEmpty) return 'Search results';
    for (final group in c.vault!.groups) {
      if (group.id == c.groupId) return group.name;
    }
    return 'All entries';
  }

  Widget _sidebar() => Ink(
    color: const Color(0xFFEEF2ED),
    padding: const EdgeInsets.fromLTRB(12, 24, 12, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 0, 18),
          child: Text(
            'VAULT',
            style: TextStyle(
              color: muted,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.4,
            ),
          ),
        ),
        _groupTile(null, 'All entries', Icons.grid_view_rounded),
        const SizedBox(height: 22),
        const Padding(
          padding: EdgeInsets.only(left: 16, bottom: 10),
          child: Text(
            'GROUPS',
            style: TextStyle(
              color: muted,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.4,
            ),
          ),
        ),
        Expanded(
          child: ListView(
            children: c.vault!.groups
                .map(
                  (group) => _groupTile(
                    group.id,
                    group.name,
                    Icons.folder_outlined,
                    nested: group.parentId != null,
                    group: group,
                  ),
                )
                .toList(),
          ),
        ),
        TextButton.icon(
          onPressed: _newGroup,
          icon: const Icon(Icons.create_new_folder_outlined, size: 18),
          label: const Text('New group'),
        ),
        const Divider(),
        ListTile(
          dense: true,
          leading: const Icon(Icons.cloud_outlined, size: 19),
          title: const Text('SFTP connection', style: TextStyle(fontSize: 12)),
          subtitle: Text(
            c.hasSftpConnection
                ? c.sftp['host'].toString()
                : 'Set up encrypted sync',
            style: const TextStyle(fontSize: 10),
          ),
          onTap: () => _settings(initialPage: _SettingsPage.sync),
        ),
      ],
    ),
  );
  Widget _groupTile(
    String? id,
    String name,
    IconData icon, {
    bool nested = false,
    VaultGroup? group,
  }) => Padding(
    padding: EdgeInsets.only(left: nested ? 12 : 0, bottom: 3),
    child: ListTile(
      dense: true,
      minLeadingWidth: 20,
      horizontalTitleGap: 6,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      selected: c.groupId == id && c.query.isEmpty,
      selectedTileColor: const Color(0xFFDCE8DE),
      leading: group == null
          ? Icon(icon, size: 19, color: c.groupId == id ? teal : muted)
          : VaultIcon(
              iconId: group.iconId,
              customIcon: group.customIcon,
              group: true,
              size: 19,
              color: c.groupId == id ? teal : muted,
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (id != null)
            SizedBox(
              width: 32,
              child: PopupMenuButton<String>(
                tooltip: 'Group actions',
                iconSize: 17,
                padding: EdgeInsets.zero,
                onSelected: (action) {
                  c.selectGroup(id);
                  _manageGroup(action);
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'rename',
                    child: Text('Rename group'),
                  ),
                  const PopupMenuItem(
                    value: 'delete',
                    child: Text('Delete group'),
                  ),
                ],
              ),
            ),
          EntryCountBadge(
            c.vault!.entryCount(id),
            selected: c.groupId == id && c.query.isEmpty,
          ),
        ],
      ),
      title: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 13,
          fontWeight: c.groupId == id ? FontWeight.w600 : FontWeight.normal,
        ),
      ),
      onTap: () {
        search.clear();
        c.selectGroup(id);
      },
    ),
  );
  Widget _entryIcon(VaultEntry entry, {double size = 40}) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: const Color(0xFFE9EEE6),
      borderRadius: BorderRadius.circular(size / 3),
    ),
    alignment: Alignment.center,
    child: VaultIcon(
      iconId: entry.iconId,
      customIcon: entry.customIcon,
      size: size * .65,
      color: teal,
    ),
  );
  Widget _entryRow(VaultEntry entry, bool desktop) => Material(
    color: c.selectedId == entry.id
        ? const Color(0xFFE5EEE6)
        : Colors.transparent,
    borderRadius: BorderRadius.circular(12),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () {
        c.select(entry.id);
        if (!desktop && MediaQuery.sizeOf(context).width >= 650) {
          showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            showDragHandle: true,
            builder: (_) => SizedBox(
              height: MediaQuery.sizeOf(context).height * .85,
              child: ListenableBuilder(
                listenable: c,
                builder: (_, _) {
                  final matches = c.vault?.entries.where(
                    (e) => e.id == entry.id,
                  );
                  return matches == null || matches.isEmpty
                      ? const SizedBox.shrink()
                      : _detail(matches.first);
                },
              ),
            ),
          );
        }
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(
          children: [
            _entryIcon(entry),
            const SizedBox(width: 13),
            Expanded(
              flex: 5,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                  if (!desktop) ...[
                    const SizedBox(height: 4),
                    Text(
                      entry.username.isEmpty ? 'No username' : entry.username,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: muted, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
            if (desktop)
              Expanded(
                flex: 4,
                child: Text(
                  entry.username,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
              ),
            if (!desktop && entry.hasOtp)
              IconButton(
                tooltip: 'Copy one-time code',
                icon: const Icon(Icons.timer_outlined, color: teal),
                onPressed: c.readsBlocked ? null : () => _copyOtp(entry),
              ),
            if (!desktop)
              const Icon(Icons.chevron_right_rounded, size: 19, color: muted),
          ],
        ),
      ),
    ),
  );
  Widget _empty() => Center(
    child: SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.key_outlined, color: Color(0xFF9EB0A4), size: 48),
            const SizedBox(height: 18),
            Text(
              c.query.isEmpty
                  ? 'Your vault starts here'
                  : 'No matching entries',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              c.query.isEmpty
                  ? 'Add your first password to keep it safe and close.'
                  : 'Try a title, username, website, or note.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: muted, height: 1.5),
            ),
            if (c.query.isEmpty) ...[
              const SizedBox(height: 22),
              FilledButton.icon(
                onPressed: () => _editEntry(),
                icon: const Icon(Icons.add),
                label: const Text('Add an entry'),
              ),
            ],
          ],
        ),
      ),
    ),
  );

  Widget _mobileDetail(VaultEntry entry) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            IconButton(
              tooltip: 'Back to entries',
              onPressed: () => c.select(null),
              icon: const Icon(Icons.arrow_back),
            ),
            const Text('Entry details'),
            const Spacer(),
            IconButton(
              tooltip: 'Lock vault',
              onPressed: c.lock,
              icon: const Icon(Icons.lock_outline),
            ),
          ],
        ),
      ),
      const Divider(height: 1),
      Expanded(child: _detail(entry)),
    ],
  );
  Widget _detail(VaultEntry entry) {
    final session = c.sessionRevision;
    return _EntryDetail(
      entry: entry,
      otpIdentity: (session, entry.id, entry.data['otp']),
      fetchOtp: () => c.otpCode(entry.id, session),
      onSetupOtp: () => _setupOtp(entry),
      onCopyOtp: () => _copyOtp(entry, expectedSession: session),
      onRemoveOtp: () => _removeOtp(entry),
      onCopy: _copy,
      onEdit: () => _editEntry(entry),
      onDelete: () => _deleteEntry(entry),
    );
  }

  Future<void> _exportVault() async {
    if (c.vault == null) return;
    final source = c.vault!.path;
    await _result(c.mutate('save', {}));
    if (c.error != null || c.vault == null) return;
    try {
      final bytes = await File(source).readAsBytes();
      final path = await FilePicker.platform.saveFile(
        dialogTitle: 'Export encrypted vault',
        fileName: 'RW Pass vault.kdbx',
        type: FileType.custom,
        allowedExtensions: ['kdbx'],
        bytes: bytes,
      );
      if (path != null) {
        _message(
          'Encrypted vault exported. It still requires your master password.',
        );
      }
    } catch (e) {
      _message('Export failed: $e');
    }
  }

  Future<void> _saveCopy() async {
    String? path;
    if (Platform.isAndroid || Platform.isIOS) {
      final directory = await vaultDocumentsDirectory();
      path =
          '${directory.path}/Vault-copy-${DateTime.now().millisecondsSinceEpoch}.kdbx';
    } else {
      path = await FilePicker.platform.saveFile(
        dialogTitle: 'Save an encrypted vault copy',
        fileName: 'Vault copy.kdbx',
        type: FileType.custom,
        allowedExtensions: ['kdbx'],
      );
    }
    if (path == null) return;
    if (!await MacFileAccess.authorize(path, folder: true)) {
      if (mounted) {
        _message('Select the destination folder to allow safe saves.');
      }
      return;
    }
    if (await File(path).exists()) {
      _message('Choose a new filename to protect the existing file.');
      return;
    }
    await _result(
      c.needsRecovery ? c.recover(path) : c.saveCopy(path),
      'Encrypted copy saved.',
    );
  }

  Future<void> _manageGroup(String action) async {
    final id = c.groupId;
    if (id == null) return;
    final vault = c.vault;
    if (vault == null) return;
    final group = vault.groups.firstWhere((g) => g.id == id);
    if (action.startsWith('mcp-')) {
      if (!McpService.supported || group.mcp.blocked) return;
      final mode = action.substring(4);
      final parent = vault.groups
          .where((g) => g.id == group.parentId)
          .firstOrNull;
      final willShare =
          mode == 'allow' || (mode == 'inherit' && parent?.mcp.allowed == true);
      if (willShare && !group.mcp.allowed) {
        final allow = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            scrollable: true,
            title: const Text('Share this folder?'),
            content: Text(
              'Approved MCP clients will have access to existing and future entries in “${group.name}” and its subfolders. Explicit exclusions stay private.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Share folder'),
              ),
            ],
          ),
        );
        if (allow != true || !mounted || c.vault != vault) return;
      }
      await _result(
        mcp.setAccess('group', id, mode),
        !willShare && group.mcp.allowed
            ? 'Folder sharing is off. Individually shared entries and subfolders stay shared.'
            : null,
      );
      return;
    }
    if (action == 'rename') {
      final text = TextEditingController(text: group.name);
      final route = DialogRoute<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Rename group'),
          content: TextField(
            controller: text,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Group name'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (text.text.trim().isNotEmpty) {
                  Navigator.pop(context, text.text.trim());
                }
              },
              child: const Text('Rename'),
            ),
          ],
        ),
      );
      final name = await Navigator.of(context).push(route);
      await route.completed;
      if (name != null && c.vault != null) {
        await _result(c.mutate('update_group', {'id': id, 'name': name}));
      }
      text.dispose();
    } else {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Delete “${group.name}”?'),
          content: const Text(
            'This removes the group, every entry inside it, and all nested groups. Save an encrypted copy first if you need a backup.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete group & contents'),
            ),
          ],
        ),
      );
      if (confirmed == true && c.vault != null) {
        await _result(c.mutate('delete_group', {'id': id}));
      }
    }
  }

  Future<void> _newGroup() async {
    final name = TextEditingController();
    final route = DialogRoute<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New group'),
        content: TextField(
          controller: name,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Group name'),
          onSubmitted: (value) {
            if (value.trim().isNotEmpty) Navigator.pop(context, value.trim());
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (name.text.trim().isNotEmpty) {
                Navigator.pop(context, name.text.trim());
              }
            },
            child: const Text('Create'),
          ),
        ],
      ),
    );
    final value = await Navigator.of(context).push(route);
    await route.completed;
    if (value != null && c.vault != null) {
      await _result(
        c.mutate('create_group', {
          'name': value,
          if (c.groupId != null) 'parent_id': c.groupId,
        }),
      );
    }
    name.dispose();
  }

  Widget _otpDialogTheme(Widget child) {
    if (!supportsDesktopScale) return child;
    final base = ThemeData.dark(useMaterial3: false);
    return Theme(
      data: base.copyWith(
        visualDensity: VisualDensity.compact,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xff72b7ae),
          secondary: Color(0xff72b7ae),
          surface: Color(0xff2c2e30),
        ),
        dialogTheme: const DialogThemeData(
          elevation: 0,
          backgroundColor: Color(0xff2c2e30),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(4)),
          ),
        ),
        inputDecorationTheme: const InputDecorationTheme(
          isDense: true,
          filled: true,
          fillColor: Color(0xff252729),
          border: OutlineInputBorder(),
          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        ),
      ),
      child: child,
    );
  }

  Future<void> _setupOtp(VaultEntry entry) async {
    final session = c.sessionRevision;
    if (c.busy || !c.ownsEntrySession(entry.id, session)) return;
    entry = c.vault!.entries.firstWhere((e) => e.id == entry.id);
    var initial = <String, dynamic>{};
    if (entry.hasOtp) {
      try {
        initial = await c.otpSettings(entry.id, session);
      } catch (_) {
        // An invalid imported configuration must remain repairable/removable.
        if (mounted && c.ownsEntrySession(entry.id, session)) {
          _message(
            'This entry has invalid TOTP settings. Enter a new secret to replace them.',
          );
        }
      }
    }
    if (!mounted || !c.ownsEntrySession(entry.id, session)) return;
    final config = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _otpDialogTheme(
        OtpSetupDialog(
          initialConfig: initial,
          mobile: !supportsDesktopScale,
          preview: (config) => c.previewOtp(entry.id, session, config),
        ),
      ),
    );
    initial.clear();
    if (config == null) return;
    try {
      if (mounted && c.ownsEntrySession(entry.id, session)) {
        await _result(
          c.setOtp(entry.id, session, config),
          'One-time code saved.',
        );
      }
    } finally {
      config.clear();
    }
  }

  Future<void> _copyOtp(VaultEntry entry, {int? expectedSession}) async {
    final session = expectedSession ?? c.sessionRevision;
    if (c.readsBlocked || !c.ownsEntrySession(entry.id, session)) return;
    if (!entry.otpValid) return _setupOtp(entry);
    try {
      await c.copyOtp(entry.id, session);
      if (mounted && c.ownsEntrySession(entry.id, session)) {
        _message('One-time code copied. Clipboard clears in 30 seconds.');
      }
    } catch (error) {
      if (mounted && c.ownsEntrySession(entry.id, session)) {
        _message('Could not copy the one-time code. $error');
      }
    }
  }

  Future<void> _showOtp(VaultEntry entry) async {
    final session = c.sessionRevision;
    if (c.readsBlocked || !c.ownsEntrySession(entry.id, session)) return;
    await showDialog<void>(
      context: context,
      builder: (context) => _otpDialogTheme(
        AlertDialog(
          title: const Text('Time-based one-time password'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(entry.title),
                const SizedBox(height: 16),
                OtpCodeView(
                  identity: (session, entry.id),
                  fetchCode: () => c.otpCode(entry.id, session),
                  onCopy: (_) => _copyOtp(entry, expectedSession: session),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _removeOtp(VaultEntry entry) async {
    final session = c.sessionRevision;
    if (c.busy || !c.ownsEntrySession(entry.id, session)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => _otpDialogTheme(
        AlertDialog(
          title: const Text('Remove one-time code?'),
          content: Text(
            'Remove TOTP settings from “${entry.title}”? This does not turn off two-factor authentication on the website.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Remove'),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true && mounted && c.ownsEntrySession(entry.id, session)) {
      await _result(c.removeOtp(entry.id, session), 'One-time code removed.');
    }
  }

  Future<void> _editEntry([VaultEntry? entry]) async {
    final vault = c.vault;
    if (vault == null) return;
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => _EntryEditor(
        entry: entry,
        groups: vault.groups,
        groupId: c.groupId,
        generate: () => _showGenerator(usePassword: true),
        setupOtp: entry == null ? null : () => _setupOtp(entry),
      ),
    );
    if (result != null &&
        mounted &&
        c.vault != null &&
        c.vault!.sessionId == vault.sessionId &&
        c.vault!.path == vault.path) {
      final mode = result.remove('mcp_mode') as String?;
      await _result(
        mode == null
            ? c.mutate('upsert_entry', {'entry': result})
            : mcp.saveEntry(result, mode),
        'Entry saved to your encrypted vault.',
      );
    }
  }

  Future<void> _deleteEntry(VaultEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this entry?'),
        content: Text('“${entry.title}” will be removed from this vault.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _result(
        c.mutate('delete_entry', {'id': entry.id}),
        'Entry deleted.',
      );
    }
  }

  Future<void> _generator() async {
    await _showGenerator();
  }

  Future<String?> _showGenerator({bool usePassword = false}) {
    return showDialog<String>(
      context: context,
      builder: (_) => PasswordGenerator(
        generate: c.generatePassword,
        onCopy: _copy,
        initialOptions: c.generatorOptions,
        onOptionsChanged: c.rememberGeneratorOptions,
        usePassword: usePassword,
      ),
    );
  }

  Future<void> _settings({
    _SettingsPage initialPage = _SettingsPage.general,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _Settings(
        mcp: mcp,
        c: c,
        initialPage: initialPage,
        message: _message,
        safariPreferences: desktopWindow.safariPreferences,
      ),
    );
    if (mounted) _changed();
  }

  Future<Map<String, dynamic>?> _approveBrowser(String origin) async {
    if (mounted && c.vault == null) {
      throw const BrowserRequestError(
        'vault_locked',
        'Unlock your vault in RW Pass, then request filling again.',
      );
    }
    if (!mounted ||
        c.vault == null ||
        !c.browserEnabled ||
        !c.browserExtension.allowsRwPass) {
      return null;
    }
    final requestingVault = c.vault;
    final revision = c.browserRevision;
    final session = c.sessionRevision;
    await desktopWindow.show();
    if (!mounted ||
        !identical(c.vault, requestingVault) ||
        c.browserRevision != revision ||
        c.sessionRevision != session ||
        !c.browserEnabled ||
        !c.browserExtension.allowsRwPass) {
      return null;
    }
    final active = ValueNotifier(true);
    void check() {
      if (!mounted ||
          c.vault == null ||
          !identical(c.vault, requestingVault) ||
          c.browserRevision != revision ||
          c.sessionRevision != session ||
          !c.browserEnabled ||
          !c.browserExtension.allowsRwPass) {
        active.value = false;
      }
    }

    c.addListener(check);
    final candidates = c.vault!.entries
        .where((entry) => BrowserBridge.matchesOrigin(entry.url, origin))
        .toList();
    VaultEntry? result;
    try {
      result = await showDialog<VaultEntry>(
        context: context,
        builder: (context) => BrowserApprovalLifetime(
          active: active,
          child: AlertDialog(
            title: const Text('Allow browser autofill?'),
            content: SizedBox(
              width: 400,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .55,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('A browser page requested a saved login for:'),
                      const SizedBox(height: 12),
                      SelectableText(
                        origin,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 18),
                      if (candidates.isEmpty)
                        const Text(
                          'No saved entries match this exact website origin.',
                          style: TextStyle(color: muted),
                        ),
                      ...candidates.map(
                        (e) => ListTile(
                          leading: _entryIcon(e),
                          title: Text(e.title),
                          subtitle: Text(e.username),
                          onTap: () => Navigator.pop(context, e),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Deny'),
              ),
            ],
          ),
        ),
      ).timeout(const Duration(seconds: 55), onTimeout: () => null);
    } finally {
      c.removeListener(check);
      active.value = false;
    }
    if (result == null ||
        c.browserRevision != revision ||
        c.sessionRevision != session ||
        c.vault == null ||
        !c.browserEnabled ||
        !c.browserExtension.allowsRwPass ||
        !identical(c.vault, requestingVault)) {
      return null;
    }
    c.touch();
    return {
      'id': result.id,
      'title': result.title,
      'username': result.username,
      'password': result.password,
      'url': result.url,
    };
  }
}

class _EntryDetail extends StatefulWidget {
  const _EntryDetail({
    required this.entry,
    required this.onCopy,
    required this.onEdit,
    required this.onDelete,
    required this.otpIdentity,
    required this.fetchOtp,
    required this.onSetupOtp,
    required this.onCopyOtp,
    required this.onRemoveOtp,
  });
  final Object otpIdentity;
  final Future<Map<String, dynamic>> Function() fetchOtp;
  final VoidCallback onSetupOtp, onRemoveOtp;
  final Future<void> Function() onCopyOtp;
  final VaultEntry entry;
  final Future<void> Function(String) onCopy;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  @override
  State<_EntryDetail> createState() => _EntryDetailState();
}

class _EntryDetailState extends State<_EntryDetail> {
  bool reveal = false;
  @override
  void didUpdateWidget(covariant _EntryDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.id != widget.entry.id) reveal = false;
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    return Container(
      color: Colors.white,
      child: ListView(
        padding: const EdgeInsets.all(26),
        children: [
          Row(
            children: [
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  color: const Color(0xFFE9EEE6),
                  borderRadius: BorderRadius.circular(18),
                ),
                alignment: Alignment.center,
                child: VaultIcon(
                  iconId: e.iconId,
                  customIcon: e.customIcon,
                  color: teal,
                  size: 38,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Edit entry',
                onPressed: widget.onEdit,
                icon: const Icon(Icons.edit_outlined, size: 20),
              ),
              PopupMenuButton<String>(
                tooltip: 'More actions',
                onSelected: (action) {
                  if (action == 'otp') {
                    widget.onSetupOtp();
                  } else if (action == 'remove-otp') {
                    widget.onRemoveOtp();
                  } else {
                    widget.onDelete();
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'otp',
                    child: Text(
                      e.hasOtp ? 'Edit one-time code' : 'Set up one-time code',
                    ),
                  ),
                  if (e.hasOtp)
                    const PopupMenuItem(
                      value: 'remove-otp',
                      child: Text('Remove one-time code'),
                    ),
                  const PopupMenuItem(
                    value: 'delete',
                    child: Text('Delete entry'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 24),
          Text(e.title, style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 8),
          const Text(
            'LOGIN DETAILS',
            style: TextStyle(color: muted, fontSize: 10, letterSpacing: 1.3),
          ),
          const SizedBox(height: 30),
          _field('Username', e.username, copy: true),
          const SizedBox(height: 22),
          Row(
            children: [
              const Text(
                'Password',
                style: TextStyle(color: muted, fontSize: 12),
              ),
              const Spacer(),
              IconButton(
                tooltip: reveal ? 'Hide password' : 'Show password',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => reveal = !reveal),
                icon: Icon(
                  reveal
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 18,
                ),
              ),
              IconButton(
                tooltip: 'Copy password',
                visualDensity: VisualDensity.compact,
                onPressed: () => widget.onCopy(e.password),
                icon: const Icon(Icons.copy_outlined, size: 17),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            reveal ? e.password : '••••••••••••••••',
            style: passwordTextStyle.copyWith(height: 1.6),
          ),
          const SizedBox(height: 24),
          if (e.hasOtp) ...[
            OtpCodeView(
              identity: widget.otpIdentity,
              fetchCode: widget.fetchOtp,
              onCopy: (_) => widget.onCopyOtp(),
              mobile: true,
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: widget.onSetupOtp,
                child: const Text('Edit one-time code'),
              ),
            ),
          ] else
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: widget.onSetupOtp,
                icon: const Icon(Icons.timer_outlined),
                label: const Text('Set up one-time code'),
              ),
            ),
          const SizedBox(height: 16),
          if (e.url.isNotEmpty) ...[
            _field('Website', e.url, copy: true),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () async {
                  final uri = Uri.tryParse(e.url);
                  if (uri != null && ['https', 'http'].contains(uri.scheme)) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                },
                icon: const Icon(Icons.open_in_new, size: 15),
                label: const Text('Open website'),
              ),
            ),
            const SizedBox(height: 20),
          ],
          const Divider(),
          const SizedBox(height: 20),
          _field('Notes', e.notes.isEmpty ? 'No notes added.' : e.notes),
          const SizedBox(height: 32),
          const Row(
            children: [
              Icon(Icons.shield_outlined, size: 15, color: teal),
              SizedBox(width: 7),
              Expanded(
                child: Text(
                  'Protected inside your encrypted vault',
                  style: TextStyle(color: muted, fontSize: 11),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _field(String label, String value, {bool copy = false}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Text(label, style: const TextStyle(color: muted, fontSize: 12)),
          const Spacer(),
          if (copy)
            IconButton(
              tooltip: 'Copy ${label.toLowerCase()}',
              visualDensity: VisualDensity.compact,
              onPressed: () => widget.onCopy(value),
              icon: const Icon(Icons.copy_outlined, size: 17),
            ),
        ],
      ),
      const SizedBox(height: 7),
      SelectableText(
        value.isEmpty ? '—' : value,
        style: const TextStyle(height: 1.5),
      ),
    ],
  );
}

class _EntryEditor extends StatefulWidget {
  const _EntryEditor({
    this.entry,
    required this.groups,
    this.groupId,
    required this.generate,
    this.setupOtp,
  });
  final VaultEntry? entry;
  final List<VaultGroup> groups;
  final String? groupId;
  final Future<String?> Function() generate;
  final VoidCallback? setupOtp;
  @override
  State<_EntryEditor> createState() => _EntryEditorState();
}

class _EntryEditorState extends State<_EntryEditor> {
  late final title = TextEditingController(text: widget.entry?.title);
  late final username = TextEditingController(text: widget.entry?.username);
  late final password = TextEditingController(text: widget.entry?.password);
  late final url = TextEditingController(text: widget.entry?.url);
  late final notes = TextEditingController(text: widget.entry?.notes);
  late String? group = widget.entry?.groupId ?? widget.groupId;
  late String mcpMode = widget.entry?.mcp.mode ?? 'inherit';

  late final String originalPattern =
      widget.entry?.data['auto_type'] as String? ?? '';
  late String pattern =
      autoTypePatterns.containsKey(originalPattern) ||
          originalPattern == 'imported'
      ? originalPattern
      : 'custom';
  late final customPattern = TextEditingController(
    text: validAutoTypeSequence(originalPattern)
        ? originalPattern
        : '{USERNAME}{TAB}{PASSWORD}',
  );
  String get sequence =>
      pattern == 'custom' ? customPattern.text.trim().toUpperCase() : pattern;

  Widget _autoTypeRule() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        key: const ValueKey('auto-type-pattern'),
        initialValue: pattern,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Auto-Type pattern'),
        items: [
          for (final option in autoTypePatterns.entries)
            DropdownMenuItem(
              value: option.key,
              child: Text(option.value, overflow: TextOverflow.ellipsis),
            ),
          if (originalPattern == 'imported')
            const DropdownMenuItem(
              value: 'imported',
              child: Text('Keep imported sequence'),
            ),
          const DropdownMenuItem(
            value: 'custom',
            child: Text('Custom sequence…'),
          ),
        ],
        onChanged: (value) {
          if (value != null) setState(() => pattern = value);
        },
      ),
      if (pattern == 'custom')
        TextField(
          key: const ValueKey('custom-auto-type'),
          controller: customPattern,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(
            labelText: 'Sequence',
            helperMaxLines: 3,
            helperText:
                'Use {USERNAME}, {PASSWORD} and {TOTP} once each at most. Separate fields with 1–3 {TAB} tokens.',
          ),
        ),
      if (pattern != 'off')
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text(
            'MCP uses the saved HTTPS origin. Default follows the folder sequence. Auto-Type never presses Enter.',
            style: TextStyle(fontSize: 12),
          ),
        ),
    ],
  );

  Widget _mcpRule() {
    final folder = widget.groups
        .where((g) => group == null ? g.parentId == null : g.id == group)
        .firstOrNull;
    final access = folder?.mcp;
    final blocked = access == null || access.blocked;
    final shared =
        !blocked &&
        (mcpMode == 'allow' ||
            mcpMode == 'type' ||
            mcpMode == 'inherit' && access.allowed);
    final status = blocked
        ? 'Unavailable in this folder'
        : mcpMode == 'type'
        ? 'Auto-Type only'
        : mcpMode == 'inherit'
        ? (shared ? 'Shared via folder' : 'Private via folder')
        : shared
        ? 'Always shared'
        : 'Always private';
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Wrap(
        spacing: 16,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.hub_outlined, size: 18, color: shared ? teal : muted),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'MCP access',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    status,
                    style: TextStyle(
                      fontSize: 12,
                      color: shared ? teal : muted,
                    ),
                  ),
                ],
              ),
            ],
          ),
          SegmentedButton<String>(
            key: const ValueKey('entry-mcp-rule'),
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: [
              const ButtonSegment(
                value: 'inherit',
                label: Text('Folder'),
                tooltip: 'Use the folder rule',
              ),
              const ButtonSegment(
                value: 'allow',
                label: Text('On'),
                tooltip: 'Share with MCP',
              ),
              if (McpAutoType.supported || mcpMode == 'type')
                const ButtonSegment(
                  value: 'type',
                  label: Text('Type only'),
                  tooltip:
                      'Share metadata and allow typing, but deny password, notes and code reads',
                ),
              const ButtonSegment(
                value: 'deny',
                label: Text('Off'),
                tooltip: 'Exclude from MCP',
              ),
            ],
            selected: {mcpMode},
            onSelectionChanged: blocked
                ? null
                : (value) => setState(() => mcpMode = value.single),
          ),
        ],
      ),
    );
  }

  bool reveal = false;
  String? error;
  @override
  void dispose() {
    customPattern.dispose();
    for (final field in [title, username, password, url, notes]) {
      field.clear();
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.entry == null ? 'Add an entry' : 'Edit entry'),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: title,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Title',
                hintText: 'e.g. Personal email',
              ),
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              isExpanded: true,
              value: group ?? '',
              items: [
                const DropdownMenuItem(value: '', child: Text('Vault root')),
                ...widget.groups.map(
                  (g) => DropdownMenuItem(value: g.id, child: Text(g.name)),
                ),
              ],
              onChanged: (value) =>
                  setState(() => group = value == '' ? null : value),
              decoration: const InputDecoration(labelText: 'Group'),
            ),
            if (supportsDesktopScale && McpService.supported) _mcpRule(),
            if (McpAutoType.supported) _autoTypeRule(),
            const SizedBox(height: 14),
            TextField(
              controller: username,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Username or email'),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: password,
              style: passwordTextStyle,
              obscureText: !reveal,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'Password',
                suffixIcon: IconButton(
                  tooltip: reveal ? 'Hide password' : 'Show password',
                  onPressed: () => setState(() => reveal = !reveal),
                  icon: Icon(
                    reveal
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () async {
                  try {
                    final generated = await widget.generate();
                    if (mounted && generated != null) {
                      setState(() => password.text = generated);
                    }
                  } catch (e) {
                    if (mounted) setState(() => error = e.toString());
                  }
                },
                icon: const Icon(Icons.autorenew, size: 17),
                label: const Text('Generate strong password'),
              ),
            ),
            if (widget.setupOtp != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: widget.setupOtp,
                  icon: const Icon(Icons.timer_outlined, size: 17),
                  label: const Text('Set up one-time code'),
                ),
              ),
            TextField(
              controller: url,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Website',
                hintText: 'https://example.com',
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: notes,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: 'Notes',
                alignLabelWithHint: true,
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (pattern == 'custom' && !validAutoTypeSequence(sequence)) {
            setState(
              () => error =
                  'Invalid Auto-Type sequence. Use field tokens separated by Tab.',
            );
            return;
          }
          if (McpAutoType.supported && mcpMode == 'type' && sequence == 'off') {
            setState(
              () => error = 'Choose an Auto-Type pattern or change MCP access.',
            );
            return;
          }
          if (title.text.trim().isEmpty) {
            setState(() => error = 'Give this entry a title.');
            return;
          }
          FocusScope.of(context).unfocus();
          Navigator.pop(context, {
            if (widget.entry != null) ...widget.entry!.data,
            if (McpAutoType.supported && sequence != originalPattern)
              'auto_type_edit': sequence,
            if (mcpMode != (widget.entry?.mcp.mode ?? 'inherit'))
              'mcp_mode': mcpMode,
            if (group != null) 'group_id': group,
            if (group == null) 'group_id': null,
            'title': title.text.trim(),
            'username': username.text,
            'password': password.text,
            'url': url.text.trim(),
            'notes': notes.text,
          });
        },
        child: const Text('Save entry'),
      ),
    ],
  );
}

enum _SettingsPage {
  general('General'),
  security('Security'),
  sync('Sync'),
  browser('Browser'),
  mcp('MCP'),
  autofill('Autofill');

  const _SettingsPage(this.label);
  final String label;
}

class _Settings extends StatefulWidget {
  final McpService mcp;
  const _Settings({
    required this.mcp,
    required this.safariPreferences,
    required this.c,
    required this.initialPage,
    required this.message,
  });
  final VaultController c;
  final _SettingsPage initialPage;
  final Future<bool> Function() safariPreferences;
  final void Function(String) message;
  @override
  State<_Settings> createState() => _SettingsState();
}

class _SettingsState extends State<_Settings> {
  late final _packageInfo = PackageInfo.fromPlatform();
  late final host = TextEditingController(text: widget.c.sftp['host']);
  late final port = TextEditingController(
    text: (widget.c.sftp['port'] ?? 22).toString(),
  );
  late final username = TextEditingController(text: widget.c.sftp['username']);
  late final password = TextEditingController(text: widget.c.sftp['password']);
  late final keyPath = TextEditingController(
    text: widget.c.sftp['private_key_path'],
  );
  late final keyPassword = TextEditingController(
    text: widget.c.sftp['private_key_passphrase'],
  );
  late final remote = TextEditingController(text: widget.c.sftp['remote_path']);
  late final backupCount = TextEditingController(
    text: (widget.c.sftp['backup_count'] ?? 10).toString(),
  );
  int get validatedBackupCount {
    final count = int.tryParse(backupCount.text.trim());
    if (count == null || count < 0 || count > 1000) {
      throw const CoreException(
        'Enter a backup limit from 0 to 1000. Use 0 to keep all backups.',
      );
    }
    return count;
  }

  late String? fingerprint = widget.c.sftp['host_key_sha256'];
  String? detectedFingerprint;
  late SftpAuthMethod authMethod = SftpAuthMethod.fromConfig(widget.c.sftp);
  String? error;
  bool working = false;
  @override
  void initState() {
    super.initState();
    widget.c.addListener(_controllerChanged);
  }

  void _controllerChanged() {
    if (mounted) setState(() {});
  }

  Map<String, dynamic> get config => {
    'host': host.text.trim(),
    'port': int.tryParse(port.text) ?? 22,
    'username': username.text.trim(),
    'remote_path': remote.text.trim(),
    'backup_count': validatedBackupCount,
    'auth_method': authMethod.id,
    if (authMethod == SftpAuthMethod.password && password.text.isNotEmpty)
      'password': password.text,
    if (authMethod == SftpAuthMethod.privateKey) ...{
      if (keyPath.text.isNotEmpty) 'private_key_path': keyPath.text.trim(),
      if (keyPassword.text.isNotEmpty)
        'private_key_passphrase': keyPassword.text,
    },
    if (fingerprint != null) 'host_key_sha256': fingerprint,
  };
  @override
  void dispose() {
    widget.c.removeListener(_controllerChanged);
    for (final field in [
      host,
      port,
      username,
      password,
      keyPath,
      keyPassword,
      remote,
      backupCount,
    ]) {
      field.clear();
      field.dispose();
    }
    super.dispose();
  }

  void invalidateTrust(String _) => setState(() {
    fingerprint = null;
    detectedFingerprint = null;
  });
  Future<void> action(Future<void> Function() operation) async {
    if (working) return;
    setState(() {
      working = true;
      error = null;
    });
    try {
      await operation();
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> _probe() => action(() async {
    if (host.text.trim().isEmpty || username.text.trim().isEmpty) {
      throw const CoreException('Enter a host and username first.');
    }
    final snapshot = config;
    final resolved = await widget.c.resolveSftpConfig(snapshot);
    dynamic response;
    try {
      response = await widget.c.core.call('sftp_probe', {'config': resolved});
    } finally {
      resolved.clear();
      snapshot.remove('password');
      snapshot.remove('private_key_passphrase');
    }
    if (!mounted ||
        snapshot['host'] != host.text.trim() ||
        snapshot['port'] != (int.tryParse(port.text) ?? 22)) {
      return;
    }
    setState(() {
      detectedFingerprint = response['fingerprint'];
    });
  });
  Future<void> _download() => action(() async {
    if (fingerprint == null) {
      throw const CoreException(
        'Probe and explicitly trust the server fingerprint first.',
      );
    }
    String? path;
    if (Platform.isAndroid || Platform.isIOS) {
      final directory = await vaultDocumentsDirectory();
      path =
          '${directory.path}/Remote-${DateTime.now().millisecondsSinceEpoch}.kdbx';
    } else {
      path = await FilePicker.platform.saveFile(
        dialogTitle: 'Save encrypted offline cache',
        fileName: 'Remote vault.kdbx',
        type: FileType.custom,
        allowedExtensions: ['kdbx'],
      );
    }
    if (path == null) return;
    if (!await MacFileAccess.authorize(path, folder: true)) {
      throw const CoreException(
        'Select the destination folder to allow safe saves.',
      );
    }
    if (await File(path).exists()) {
      throw const CoreException(
        'Choose a new cache filename to protect your existing vault.',
      );
    }
    final snapshot = config;
    final downloaded = await widget.c.downloadSftp(snapshot, cachePath: path);
    final cachePath = downloaded['cache_path'] as String;
    widget.c.lastPath = cachePath;
    await widget.c.preferences?.setString('lastPath', cachePath);
    widget.c.configureSftp(snapshot, cachePath: cachePath);
    await widget.c.saveSettings();
    if (mounted) {
      widget.message(
        'Encrypted offline cache downloaded. Open the recent vault with its master password.',
      );
    }
  });
  Widget _generalSettings(VaultController c) => ListView(
    children: [
      const _SettingsHeading(
        'Appearance',
        'Adjust the size of text and controls.',
      ),
      DropdownButtonFormField<int>(
        key: const ValueKey('desktop-ui-scale'),
        value: c.desktopUiScalePercent,
        decoration: const InputDecoration(
          labelText: 'Interface size',
          helperText: 'Text and controls',
        ),
        items: [
          for (var percent = 75; percent <= 150; percent += 5)
            DropdownMenuItem(value: percent, child: Text('$percent%')),
        ],
        onChanged: (percent) async {
          if (percent == null) return;
          await c.setDesktopUiScale(percent);
          if (mounted) setState(() {});
        },
      ),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton(
          onPressed: c.desktopUiScalePercent == 100
              ? null
              : () async {
                  await c.setDesktopUiScale(100);
                  if (mounted) setState(() {});
                },
          child: const Text('Reset to 100%'),
        ),
      ),
      const _SettingsHeading(
        'Window behavior',
        'Choose what happens when you close the window.',
        separated: true,
      ),
      SwitchListTile(
        key: const ValueKey('close-to-tray'),
        contentPadding: EdgeInsets.zero,
        value: c.closeToTray,
        onChanged: (value) => action(() async {
          await c.setCloseToTray(value);
          if (mounted) setState(() {});
        }),
        title: const Text('Close window to system tray'),
        subtitle: const Text(
          'Keep RW Pass running when you close its window. Use Quit in the tray menu to exit. Without a system tray, the window minimizes.',
        ),
      ),
    ],
  );

  Widget _securitySettings(VaultController c) => ListView(
    children: [
      const _SettingsHeading(
        'Automatic locking',
        'Choose when RW Pass locks your vault.',
      ),
      DropdownButtonFormField<int>(
        isExpanded: true,
        value: c.lockMinutes,
        decoration: const InputDecoration(labelText: 'Lock after inactivity'),
        items: [1, 2, 5, 10, 15, 30]
            .map((n) => DropdownMenuItem(value: n, child: Text('$n minutes')))
            .toList(),
        onChanged: (v) => setState(() => c.lockMinutes = v!),
      ),
      const SizedBox(height: 14),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: c.backgroundLock,
        onChanged: (v) => setState(() => c.backgroundLock = v),
        title: Text(
          supportsDesktopScale
              ? 'Lock when window is minimized or hidden'
              : 'Lock when app enters background',
        ),
        subtitle: Text(
          supportsDesktopScale
              ? 'Includes closing the window to the system tray.'
              : 'Lock when you leave RW Pass or switch to another app.',
        ),
      ),
      const _SettingsHeading('Device unlock', '', separated: true),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.fingerprint, color: teal),
        title: Text(
          c.biometric['available'] == true
              ? (c.biometric['label'] ?? 'Biometric unlock')
              : 'Biometric unlock unavailable',
        ),
        subtitle: const Text(
          'Enable for each vault when entering its master password. Authentication is required on every unlock.',
        ),
      ),
      if (Platform.isLinux || Platform.isWindows)
        Material(
          color: const Color(0xFFFFF2D8),
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text(
                  Platform.isWindows
                      ? 'Windows Hello checks are enforced by RW Pass; the encrypted secret is protected by your Windows account. Other software running as you may decrypt it. Windows Hello may use PIN, face or fingerprint.'
                      : 'Linux fingerprint is a convenience feature. The secret is protected by your desktop keyring; fingerprint checks do not hardware-gate access as Apple Keychain does.',
                  style: const TextStyle(fontSize: 12, height: 1.6),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: c.allowWeak,
                  onChanged: (v) => setState(() => c.allowWeak = v),
                  title: Text(
                    Platform.isWindows
                        ? 'Allow weaker Windows Hello convenience unlock'
                        : 'Allow weaker Linux fingerprint unlock',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (c.hasSavedUnlockSecret)
        TextButton.icon(
          onPressed: () => action(() async {
            await c.deleteSavedUnlockSecret();
            widget.message('Saved biometric unlock secret removed.');
          }),
          icon: const Icon(Icons.key_off_outlined, size: 18),
          label: const Text('Remove saved unlock secret'),
        ),
      const _SettingsHeading(
        'Clipboard',
        'Copied values clear after 30 seconds, or immediately when you lock. The master password is never saved in app preferences.',
        separated: true,
      ),
    ],
  );

  Widget _syncSettings(VaultController c) => ListView(
    key: const ValueKey('sftp-settings-scroll'),
    children: [
      const _SettingsHeading(
        'SFTP connection',
        'Choose your server and database file. An encrypted copy stays on this device for offline use.',
      ),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: host,
              autocorrect: false,
              onChanged: invalidateTrust,
              decoration: const InputDecoration(
                labelText: 'Server host',
                hintText: 'vault.example.com',
              ),
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 95,
            child: TextField(
              controller: port,
              keyboardType: TextInputType.number,
              onChanged: invalidateTrust,
              decoration: const InputDecoration(labelText: 'Port'),
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      TextField(
        controller: remote,
        autocorrect: false,
        decoration: const InputDecoration(
          labelText: 'Remote KDBX path',
          hintText: '/home/user/vault.kdbx',
        ),
      ),
      const _SettingsHeading(
        'Authentication',
        'Choose how RW Pass signs in to your server.',
        separated: true,
      ),
      TextField(
        controller: username,
        autocorrect: false,
        decoration: const InputDecoration(labelText: 'SSH username'),
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<SftpAuthMethod>(
        key: const ValueKey('sftp-auth-method'),
        value: authMethod,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Sign-in method'),
        items: [
          for (final method in SftpAuthMethod.values)
            DropdownMenuItem(
              value: method,
              child: Text(
                method.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13),
              ),
            ),
        ],
        onChanged: working
            ? null
            : (value) => setState(() {
                authMethod = value!;
                error = null;
              }),
      ),
      const SizedBox(height: 12),
      if (authMethod == SftpAuthMethod.password)
        TextField(
          controller: password,
          style: passwordTextStyle,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(labelText: 'SSH password'),
        ),
      if (authMethod == SftpAuthMethod.privateKey) ...[
        TextField(
          controller: keyPath,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: 'Private key path',
            suffixIcon: IconButton(
              tooltip: 'Choose SSH private key',
              onPressed: () async {
                final result = await FilePicker.platform.pickFiles();
                if (mounted && result?.files.single.path != null) {
                  final selected = result!.files.single.path!;
                  if (await MacFileAccess.authorize(selected) && mounted) {
                    keyPath.text = selected;
                  } else if (mounted) {
                    widget.message('Could not retain access to this SSH key.');
                  }
                }
              },
              icon: const Icon(Icons.folder_open_outlined),
            ),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: keyPassword,
          style: passwordTextStyle,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(labelText: 'Key passphrase'),
        ),
      ],
      if (authMethod == SftpAuthMethod.managedKey)
        ManagedSftpKeyPanel(
          key: const ValueKey('managed-sftp-key'),
          loadKey: c.ensureManagedSftpKey,
          onCopy: (value) async {
            await c.copy(value);
            if (mounted) {
              widget.message(
                'Public key copied. Add it to your server’s authorized_keys.',
              );
            }
          },
        ),

      const SizedBox(height: 12),
      const Text(
        'Connection passwords and key passphrases are forgotten when the vault locks.',
        style: TextStyle(color: muted, fontSize: 12, height: 1.6),
      ),
      const _SettingsHeading(
        'Server verification',
        'Check the server’s fingerprint before trusting this connection.',
        separated: true,
      ),
      OutlinedButton.icon(
        onPressed: working || c.busy ? null : _probe,
        icon: const Icon(Icons.travel_explore, size: 19),
        label: const Text('Probe server fingerprint'),
      ),
      if (detectedFingerprint != null) ...[
        const SizedBox(height: 16),
        const Text(
          'Compare this fingerprint with your server through a trusted channel before accepting it.',
          style: TextStyle(fontSize: 12, color: muted, height: 1.6),
        ),
        const SizedBox(height: 10),
        SelectableText(
          detectedFingerprint!,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: working
              ? null
              : () => setState(() {
                  fingerprint = detectedFingerprint;
                  detectedFingerprint = null;
                }),
          icon: const Icon(Icons.verified_user_outlined, size: 18),
          label: const Text('I verified this fingerprint. Trust server.'),
        ),
      ],
      if (fingerprint != null) ...[
        const SizedBox(height: 14),
        const Row(
          children: [
            Icon(Icons.verified_user, size: 17, color: teal),
            SizedBox(width: 7),
            Expanded(
              child: Text(
                'Server fingerprint pinned',
                style: TextStyle(color: teal, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SelectableText(
          fingerprint!,
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: 11,
            color: muted,
          ),
        ),
      ],
      const _SettingsHeading(
        'Automatic synchronization',
        'Save locally first, then check both copies. Offline edits stay saved; conflicting copies are kept for review.',
        separated: true,
      ),
      SwitchListTile.adaptive(
        key: const ValueKey('sync-on-unlock'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Sync after unlocking'),
        subtitle: const Text(
          'Check for server changes after password or fingerprint unlock. Also upload pending offline edits when safe.',
        ),
        value: c.syncOnUnlock,
        onChanged: working
            ? null
            : (value) => setState(() => c.syncOnUnlock = value),
      ),
      SwitchListTile.adaptive(
        key: const ValueKey('sync-after-save'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Sync after saving changes'),
        subtitle: const Text(
          'Automatically sync saved entries, groups and browser changes. Nearby saves are combined into one sync.',
        ),
        value: c.syncAfterSave,
        onChanged: working
            ? null
            : (value) => setState(() => c.syncAfterSave = value),
      ),
      const _SettingsHeading(
        'Server backups',
        'Keep previous encrypted versions of this database on the server.',
        separated: true,
      ),
      TextField(
        key: const ValueKey('sftp-backup-count'),
        controller: backupCount,
        enabled: !working && !c.busy,
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(
          labelText: 'Backups to keep',
          helperText: 'Default: 10. Use 0 to keep all (maximum limit: 1000).',
          helperMaxLines: 3,
        ),
      ),
      const SizedBox(height: 12),
      const Text(
        'Cleanup runs after the next verified upload. The newest recovery copy is always kept.',
        style: TextStyle(color: muted, fontSize: 12, height: 1.6),
      ),
      const _SettingsHeading(
        'Sync actions',
        'Connect the open vault or download a new encrypted offline copy.',
        separated: true,
      ),
      FilledButton.icon(
        onPressed: working || c.busy
            ? null
            : () => action(() async {
                if (c.vault == null) {
                  throw const CoreException(
                    'Open the local encrypted cache before synchronizing, or download a new cache below.',
                  );
                }
                c.configureSftp(config, cachePath: c.vault!.path);
                await c.saveSettings();
                final ok = await c.synchronize();
                if (!ok) {
                  throw CoreException(c.error ?? 'Sync failed.');
                }
                widget.message('Encrypted vault synchronized.');
              }),
        icon: const Icon(Icons.sync),
        label: const Text('Save connection & sync'),
      ),
      const SizedBox(height: 10),
      TextButton.icon(
        onPressed: working || c.busy ? null : _download,
        icon: const Icon(Icons.cloud_download_outlined),
        label: const Text('Download a new encrypted offline cache'),
      ),
    ],
  );

  Widget _browserSettings(VaultController c) => ListView(
    key: const ValueKey('browser-settings-scroll'),
    children: [
      const _SettingsHeading(
        'Browser integration',
        'Connect your browser extension to RW Pass. Choose a matching account in your browser while the vault is unlocked.',
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: c.browserEnabled,
        onChanged: Platform.isLinux || Platform.isMacOS || Platform.isWindows
            ? (v) => action(() async {
                await c.setBrowserIntegration(enabled: v);
                if (mounted) setState(() {});
              })
            : null,
        title: const Text('Allow browser integration'),
        subtitle: const Text(
          'Logins are available only while unlocked. Clicking the browser unlock icon brings RW Pass forward.',
        ),
      ),
      const SizedBox(height: 16),
      if (!MacFileAccess.sandboxed)
        DropdownButtonFormField<BrowserExtension>(
          key: const ValueKey('browser-extension-mode'),
          value: c.browserExtension,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Browser extension'),
          items: [
            for (final extension in BrowserExtension.values)
              DropdownMenuItem(value: extension, child: Text(extension.label)),
          ],
          onChanged: working
              ? null
              : (extension) => action(() async {
                  if (extension != null) {
                    await c.setBrowserIntegration(extension: extension);
                  }
                  if (mounted) setState(() {});
                }),
        ),
      const SizedBox(height: 12),
      Text(
        c.browserExtension == BrowserExtension.both
            ? 'RW Pass Browser shows matching logins and current one-time codes while unlocked. Pairing, saving changes and separate fresh-code requests need approval in RW Pass. Extensions using legacy autofill ask you to approve each fill in the app.'
            : c.browserExtension == BrowserExtension.keepassxc
            ? 'Pair RW Pass Browser with a named connection. Choose a login in your browser while unlocked. Pairing, saving changes and separate fresh-code requests need approval in RW Pass.'
            : 'Extensions using legacy autofill ask you to choose a login for the exact website and approve each fill in the app.',
        style: const TextStyle(fontSize: 12, color: muted, height: 1.6),
      ),
      const _SettingsHeading(
        'Connected browsers',
        'Browser connections saved in the current vault. Remove an unused connection to revoke its access and reuse its name.',
        separated: true,
      ),
      BrowserConnections(controller: c),
      if (Platform.isMacOS) ...[
        _SettingsHeading(
          'Safari',
          MacFileAccess.sandboxed
              ? 'This edition connects to Safari. Enable RW Pass Browser in Safari Extensions, allow access on the sites you use, unlock your vault and click Connect in Safari.'
              : 'Enable RW Pass Browser in Safari Extensions and allow access to the sites you use. Select RW Pass Browser or Both above, unlock your vault and click Connect in Safari.',
          separated: true,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            icon: const Icon(Icons.open_in_new),
            label: const Text('Open Safari Extensions'),
            onPressed: () async {
              final opened = await widget.safariPreferences();
              if (mounted && !opened) {
                widget.message(
                  'Open Safari → Settings → Extensions to enable RW Pass Browser.',
                );
              }
            },
          ),
        ),
      ],
      if (!MacFileAccess.sandboxed) ...[
        _SettingsHeading(
          Platform.isMacOS ? 'Firefox setup' : 'One-time browser setup',
          'Install your chosen extension and register its connection using the included browser setup guide. The selection above controls which extensions RW Pass accepts.',
          separated: true,
        ),
        SelectableText(
          'python3 scripts/install-browser-host.py --protocol '
          '${c.browserExtension.allowsKeePassxc ? 'rw_pass_browser' : 'rw_pass'}',
          style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
        ),
      ],
    ],
  );

  Widget _autofillSettings(VaultController c) => ListView(
    key: const ValueKey('autofill-settings-scroll'),
    children: [
      const _SettingsHeading(
        'Fill in other apps',
        'Choose which vault your device’s autofill service can use.',
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.smartphone_outlined, color: teal),
        title: const Text('System autofill'),
        subtitle: Text(
          c.autofillInfo['available'] == true
              ? 'Protected by device authentication. Available on supported iOS and Android devices.'
              : 'Unavailable on this device. Supported mobile builds provide native autofill.',
        ),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: c.autofill,
        onChanged: c.autofillInfo['available'] != true || working
            ? null
            : (v) => action(() async {
                await c.setAutofillEnabled(v);
                if (mounted) setState(() {});
                // Opening system settings can background and
                // lock the app, disposing this route. Persist
                // the snapshot association before leaving.
                if (v && mounted) {
                  await c.platform.invoke('configureAutofill');
                }
              }),
        title: const Text('Publish this vault to system autofill'),
        subtitle: const Text(
          'Keeps an independently protected encrypted copy for filling while the app is locked.',
        ),
      ),
      const _SettingsHeading(
        'Device settings',
        'Choose RW Pass as an autofill provider in your device’s settings.',
        separated: true,
      ),
      TextButton.icon(
        onPressed: () => action(() async {
          final available = await c.platform.invoke<bool>('configureAutofill');
          if (available != true) {
            throw const CoreException(
              'System autofill settings are unavailable on this device.',
            );
          }
        }),
        icon: const Icon(Icons.settings_outlined, size: 18),
        label: const Text('Open system autofill settings'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final pages = supportsDesktopScale
        ? [
            _SettingsPage.general,
            _SettingsPage.security,
            _SettingsPage.sync,
            _SettingsPage.browser,
            if (McpService.supported) _SettingsPage.mcp,
          ]
        : [_SettingsPage.security, _SettingsPage.sync, _SettingsPage.autofill];
    final requestedIndex = pages.indexOf(widget.initialPage);
    return DefaultTabController(
      length: pages.length,
      initialIndex: requestedIndex < 0 ? 0 : requestedIndex,
      child: AlertDialog(
        title: const Text('Settings'),
        content: SizedBox(
          width: 640,
          height: 570,
          child: Column(
            children: [
              TabBar(
                key: const ValueKey('settings-tabs'),
                labelPadding: const EdgeInsets.symmetric(horizontal: 12),
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                tabs: [for (final page in pages) Tab(text: page.label)],
              ),
              const SizedBox(height: 18),
              if (working) const LinearProgressIndicator(minHeight: 2),
              Expanded(
                child: TabBarView(
                  children: [
                    for (final page in pages)
                      KeyedSubtree(
                        key: ValueKey('settings-page-${page.name}'),
                        child: switch (page) {
                          _SettingsPage.general => _generalSettings(c),
                          _SettingsPage.security => _securitySettings(c),
                          _SettingsPage.sync => _syncSettings(c),
                          _SettingsPage.browser => _browserSettings(c),
                          _SettingsPage.mcp => McpSettings(widget.mcp),
                          _SettingsPage.autofill => _autofillSettings(c),
                        },
                      ),
                  ],
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              FutureBuilder<PackageInfo>(
                future: _packageInfo,
                builder: (context, snapshot) {
                  final info = snapshot.data;
                  if (info == null || info.version.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  final build = info.buildNumber;
                  return Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        build.isEmpty
                            ? 'RW Pass ${info.version}'
                            : 'RW Pass ${info.version} (build $build)',
                        style: const TextStyle(color: muted, fontSize: 12),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: working ? null : () => Navigator.pop(context),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: working || c.busy
                ? null
                : () => action(() async {
                    c.configureSftp(config);
                    await c.saveSettings();
                    if (context.mounted) Navigator.pop(context);
                  }),
            child: const Text('Save settings'),
          ),
        ],
      ),
    );
  }
}

/// Consistent section boundaries without narrowing fields on small phones.
class _SettingsHeading extends StatelessWidget {
  const _SettingsHeading(this.title, this.subtitle, {this.separated = false});
  final String title, subtitle;
  final bool separated;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (separated)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Divider(height: 1, thickness: 1, color: Color(0xFFBACCC6)),
          ),
        Semantics(
          header: true,
          child: Text(
            title,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: ink,
            ),
          ),
        ),
        if (subtitle.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            subtitle,
            style: const TextStyle(color: muted, fontSize: 12, height: 1.5),
          ),
        ],
      ],
    ),
  );
}

/// The scan starts as soon as the checkbox opens this modal. No password is
/// stored here; the short-lived authorization is consumed after vault validation.
class FingerprintSetupDialog extends StatefulWidget {
  const FingerprintSetupDialog({
    super.key,
    required this.controller,
    required this.vaultPath,
  });
  final VaultController controller;
  final String vaultPath;
  @override
  State<FingerprintSetupDialog> createState() => _FingerprintSetupDialogState();
}

class _FingerprintSetupDialogState extends State<FingerprintSetupDialog> {
  bool scanning = true;
  bool finished = false;
  String? message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) scan();
    });
  }

  Future<void> scan() async {
    setState(() {
      scanning = true;
      message = null;
    });
    final ticket = await widget.controller.prepareFingerprintUnlock(
      widget.vaultPath,
    );
    if (!mounted || finished) {
      if (ticket != null) {
        widget.controller.discardFingerprintPreparation(ticket);
      }
      return;
    }
    if (ticket != null) {
      finished = true;
      Navigator.of(context).pop(ticket);
    } else {
      setState(() {
        scanning = false;
        message = widget.controller.error ?? 'Fingerprint setup was cancelled.';
      });
    }
  }

  void cancel() {
    finished = true;
    widget.controller.cancelBiometricSetup();
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    if (!finished) widget.controller.cancelBiometricSetup();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: AlertDialog(
      title: const Text('Confirm your fingerprint'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.fingerprint, size: 64),
            const SizedBox(height: 20),
            Text(
              scanning
                  ? 'Touch the fingerprint reader with your enrolled finger now.'
                  : message!,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            if (scanning) const LinearProgressIndicator(),
            const SizedBox(height: 16),
            const Text(
              'Then enter your master password and unlock. No second scan is needed.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: cancel, child: const Text('Cancel')),
        if (!scanning)
          FilledButton(onPressed: scan, child: const Text('Try again')),
      ],
    ),
  );
}
