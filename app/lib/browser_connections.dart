import 'package:flutter/material.dart';

import 'models.dart';
import 'vault_controller.dart';

/// Manages only the names of connections in the currently unlocked vault.
class BrowserConnections extends StatefulWidget {
  const BrowserConnections({super.key, required this.controller});
  final VaultController controller;

  @override
  State<BrowserConnections> createState() => _BrowserConnectionsState();
}

class _BrowserConnectionsState extends State<BrowserConnections> {
  Vault? _vault;
  int _session = -1;
  int _generation = 0;
  List<String> _names = const [];
  String? _error;
  bool _loading = false;
  bool _removing = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _refresh();
  }

  @override
  void didUpdateWidget(covariant BrowserConnections oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      _refresh();
    }
  }

  void _changed() {
    final c = widget.controller;
    if (!identical(_vault, c.vault) || _session != c.sessionRevision) {
      _refresh();
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _refresh() async {
    final c = widget.controller;
    final vault = c.vault;
    final session = c.sessionRevision;
    final generation = ++_generation;
    setState(() {
      _vault = vault;
      _session = session;
      _names = const [];
      _error = null;
      _loading = vault != null;
    });
    if (vault == null) return;
    bool current() =>
        mounted &&
        generation == _generation &&
        session == c.sessionRevision &&
        identical(vault, c.vault);
    try {
      final names = await c.browserConnections(session, vault.path);
      if (current()) setState(() => _names = names);
    } catch (_) {
      if (current()) {
        setState(
          () => _error = 'Could not load connected browsers. Try again.',
        );
      }
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  Future<void> _remove(String name) async {
    final c = widget.controller;
    final vault = c.vault;
    final session = c.sessionRevision;
    if (vault == null || c.busy || _removing) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove browser connection?'),
        scrollable: true,
        content: Text(
          'Remove “$name” from this vault? This browser must pair again before it can connect. The connection name will be available to use again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('confirm-remove-browser'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove connection'),
          ),
        ],
      ),
    );
    if (!mounted ||
        confirmed != true ||
        session != c.sessionRevision ||
        !identical(vault, c.vault)) {
      return;
    }
    setState(() {
      _removing = true;
      _error = null;
    });
    try {
      final removed = await c.removeBrowserConnection(
        name,
        session,
        vault.path,
      );
      if (mounted &&
          session == c.sessionRevision &&
          c.vault?.path == vault.path) {
        if (!removed) {
          setState(
            () => _error =
                c.error ?? 'Could not remove this connection. Try again.',
          );
        }
      }
    } finally {
      if (mounted) setState(() => _removing = false);
    }
  }

  @override
  void dispose() {
    ++_generation;
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final working = _loading || _removing || c.busy;
    return Column(
      key: const ValueKey('connected-browsers'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (c.vault == null)
          const Text('Unlock a vault to manage its connected browsers.')
        else ...[
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (!_loading && _names.isEmpty && _error == null)
            const Text('No browsers are connected to this vault.'),
          for (final name in _names)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  const Icon(Icons.web_outlined, size: 20),
                  const SizedBox(width: 10),
                  Expanded(child: Text(name)),
                  const SizedBox(width: 8),
                  TextButton(
                    key: ValueKey('remove-browser-$name'),
                    onPressed: working ? null : () => _remove(name),
                    child: const Text('Remove'),
                  ),
                ],
              ),
            ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: working ? null : _refresh,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(_error == null ? 'Refresh connections' : 'Retry'),
            ),
          ),
        ],
      ],
    );
  }
}
