import 'dart:async';

import 'package:flutter/material.dart';
import 'vault_controller.dart';

enum SavedBiometricUnlockResult { unlocked, password, cancelled }

Future<SavedBiometricUnlockResult> showSavedBiometricUnlockDialog(
  BuildContext context, {
  required VaultController controller,
  required String vaultPath,
  required String label,
}) async {
  final route = DialogRoute<SavedBiometricUnlockResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => SavedBiometricUnlockDialog(
      controller: controller,
      vaultPath: vaultPath,
      label: label,
    ),
  );
  final result = await Navigator.of(context, rootNavigator: true).push(route);
  await route.completed;
  return result ?? SavedBiometricUnlockResult.cancelled;
}

/// Uses an already saved key. Setup/enrollment is a separate password workflow.
class SavedBiometricUnlockDialog extends StatefulWidget {
  const SavedBiometricUnlockDialog({
    super.key,
    required this.controller,
    required this.vaultPath,
    required this.label,
  });

  final VaultController controller;
  final String vaultPath;
  final String label;

  @override
  State<SavedBiometricUnlockDialog> createState() =>
      _SavedBiometricUnlockDialogState();
}

class _SavedBiometricUnlockDialogState
    extends State<SavedBiometricUnlockDialog> {
  bool _scanning = false;
  bool _finished = false;
  bool _ending = false;
  bool _missingKey = false;
  String? _error;
  late final int _session;
  late final WeakReference<Object>? _initialVault;
  int? _scanRevision;
  Route<SavedBiometricUnlockResult>? _route;

  @override
  void initState() {
    super.initState();
    _session = widget.controller.sessionRevision;
    final initialVault = widget.controller.vault;
    _initialVault = initialVault == null ? null : WeakReference(initialVault);
    widget.controller.addListener(_sessionChanged);
    // Exactly once per visible route, never on rebuild or repeated requests.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_finished) _scan();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of<SavedBiometricUnlockResult>(context);
  }

  void _close(SavedBiometricUnlockResult result) {
    final route = _route;
    if (!mounted || route?.isActive != true) return;
    if (route!.isCurrent) {
      Navigator.pop(context, result);
    } else {
      Navigator.of(context).removeRoute(route, result);
    }
  }

  void _sessionChanged() {
    if (!_finished && widget.controller.sessionRevision != _session) {
      unawaited(_finish(SavedBiometricUnlockResult.cancelled));
    }
  }

  Future<void> _scan() async {
    if (_scanning || _finished) return;
    if (widget.controller.busy) {
      setState(
        () => _error = 'Wait for the current vault operation, then try again.',
      );
      return;
    }
    setState(() {
      _scanning = true;
      _error = null;
    });
    final pending = widget.controller.biometricUnlock(
      vaultPath: widget.vaultPath,
    );
    _scanRevision = widget.controller.operationRevision;
    final unlocked = await pending;
    if (!mounted || _finished) return;
    if (unlocked && widget.controller.vault?.path == widget.vaultPath) {
      _finished = true;
      _close(SavedBiometricUnlockResult.unlocked);
    } else {
      final present = await widget.controller.unlockSecretPresenceFor(
        widget.vaultPath,
      );
      if (!mounted || _finished) return;
      setState(() {
        _scanning = false;
        _missingKey = present == false;
        _error =
            widget.controller.error ?? '${widget.label} unlock was cancelled.';
      });
    }
  }

  Future<void> _cancelOwnedScan() async {
    if (_scanRevision == widget.controller.operationRevision) {
      await widget.controller.cancelBiometricUnlock();
    }
  }

  Future<void> _finish(SavedBiometricUnlockResult result) async {
    if (_finished) return;
    _finished = true;
    setState(() => _ending = true);
    await _cancelOwnedScan();
    if (!mounted) return;
    final vault = widget.controller.vault;
    final accepted =
        vault != null &&
        vault.path == widget.vaultPath &&
        !identical(vault, _initialVault?.target);
    _close(
      accepted
          ? SavedBiometricUnlockResult.unlocked
          : widget.controller.needsRecovery
          ? SavedBiometricUnlockResult.cancelled
          : result,
    );
  }

  @override
  void dispose() {
    widget.controller.removeListener(_sessionChanged);
    if (!_finished) unawaited(_cancelOwnedScan());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: AlertDialog(
      key: const ValueKey('saved-biometric-unlock'),
      title: const Text('Unlock your vault'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.vaultPath.split(RegExp(r'[/\\]')).last),
              const SizedBox(height: 24),
              Icon(
                widget.label.toLowerCase().contains('face')
                    ? Icons.face_outlined
                    : Icons.fingerprint,
                size: 56,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                _ending
                    ? 'Cancelling unlock…'
                    : _error ??
                          (widget.label == 'Fingerprint'
                              ? 'Touch your fingerprint reader to unlock.'
                              : 'Use ${widget.label} to unlock.'),
                textAlign: TextAlign.center,
              ),
              if (_scanning || _ending) ...[
                const SizedBox(height: 18),
                const LinearProgressIndicator(),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('saved-biometric-cancel'),
          onPressed: _ending
              ? null
              : () => _finish(SavedBiometricUnlockResult.cancelled),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const ValueKey('saved-biometric-password'),
          onPressed: _ending
              ? null
              : () => _finish(SavedBiometricUnlockResult.password),
          child: const Text('Use password'),
        ),
        if (!_scanning && !_ending && !_missingKey)
          FilledButton(
            key: const ValueKey('saved-biometric-retry'),
            onPressed: _scan,
            child: const Text('Try again'),
          ),
      ],
    ),
  );
}
