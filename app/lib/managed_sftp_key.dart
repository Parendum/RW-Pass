import 'package:flutter/material.dart';
import 'core_bridge.dart';

/// Displays only the public half of the device's SSH key. The native core owns
/// generation and private-key storage; no private bytes enter this widget.
class ManagedSftpKeyPanel extends StatefulWidget {
  const ManagedSftpKeyPanel({
    super.key,
    required this.loadKey,
    required this.onCopy,
  });
  final Future<Map<String, dynamic>> Function() loadKey;
  final Future<void> Function(String) onCopy;

  @override
  State<ManagedSftpKeyPanel> createState() => _ManagedSftpKeyPanelState();
}

class _ManagedSftpKeyPanelState extends State<ManagedSftpKeyPanel> {
  int _revision = 0;
  bool _loading = true;
  bool _copying = false;
  String? _publicKey;
  String? _fingerprint;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final revision = ++_revision;
    setState(() {
      _loading = true;
      _error = null;
      _publicKey = null;
      _fingerprint = null;
    });
    try {
      final result = await widget.loadKey();
      if (!mounted || revision != _revision) return;
      setState(() {
        _publicKey = result['public_key'] as String;
        _fingerprint = result['fingerprint'] as String;
      });
    } catch (error) {
      if (!mounted || revision != _revision) return;
      setState(
        () => _error = error is CoreException
            ? error.message
            : 'Could not prepare this device’s SSH key. Try again.',
      );
    } finally {
      if (mounted && revision == _revision) setState(() => _loading = false);
    }
  }

  Future<void> _copy() async {
    final key = _publicKey;
    if (key == null || _copying) return;
    final revision = _revision;
    setState(() {
      _copying = true;
      _error = null;
    });
    try {
      await widget.onCopy(key);
    } catch (_) {
      if (mounted && revision == _revision) {
        setState(() => _error = 'Could not copy the public key. Try again.');
      }
    } finally {
      if (mounted && revision == _revision) setState(() => _copying = false);
    }
  }

  @override
  void dispose() {
    _revision++;
    _publicKey = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'This key belongs to this device. Add its public key as a new line in ~/.ssh/authorized_keys for your SSH user on the server. RW Pass keeps the private key on this device.',
          style: TextStyle(fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 12),
        if (_loading)
          const Row(
            children: [
              SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 10),
              Expanded(child: Text('Preparing this device’s SSH key…')),
            ],
          ),
        if (_publicKey != null) ...[
          SelectableText(
            _publicKey!,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
          const SizedBox(height: 8),
          Text(
            'Device key fingerprint: $_fingerprint',
            style: const TextStyle(fontSize: 11),
            overflow: TextOverflow.ellipsis,
            maxLines: 2,
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _copying ? null : _copy,
            icon: const Icon(Icons.copy_outlined, size: 18),
            label: Text(_copying ? 'Copying…' : 'Copy public key'),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(_error!, style: TextStyle(color: colors.error, fontSize: 12)),
          if (_publicKey == null)
            TextButton.icon(
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry key setup'),
            ),
        ],
      ],
    );
  }
}
