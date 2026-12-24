import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'mcp_service.dart';
import 'models.dart';

String _summary(Vault vault) {
  final count = vault.entries.where((e) => e.mcp.allowed).length;
  return "${vault.name} · $count shared ${count == 1 ? 'entry' : 'entries'}";
}

Future<bool> confirmMcp(
  BuildContext context,
  Vault vault,
  String client,
  Future<void> cancelled,
) async {
  final navigator = Navigator.of(context);
  final route = DialogRoute<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: const Text('Allow MCP access?'),
      content: SizedBox(
        width: 430,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(client, style: Theme.of(context).textTheme.titleLarge),
            const Text(
              'Client name is self-reported. Only allow a request you just started.',
            ),
            const SizedBox(height: 16),
            Text(
              _summary(vault),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Text(
              'This client can read shared passwords, notes and current 2FA codes, and create new shared entries. New sharing rules apply immediately.',
            ),
            const SizedBox(height: 12),
            const Text(
              'The agent may send secrets to its provider or save them in chat history. Access ends on lock, disconnect or revocation in Settings → MCP.',
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Deny'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Allow for this session'),
        ),
      ],
    ),
  );
  unawaited(
    cancelled.then((_) {
      if (navigator.mounted && route.isActive) {
        navigator.removeRoute(route, false);
      }
    }),
  );
  return await navigator.push(route) ?? false;
}

class McpSettings extends StatelessWidget {
  const McpSettings(this.service, {super.key});
  final McpService service;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: service,
    builder: (context, _) {
      final active = service.sessions.toList();
      final command = McpService.command;
      return ListView(
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable local MCP server'),
            subtitle: const Text(
              'Ask once per agent connection and unlocked vault. Locking ends all grants.',
            ),
            value: service.enabled,
            onChanged: service.changing ? null : service.setEnabled,
          ),
          if (service.error case final message?)
            Text(
              message,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('MCP command · stdio'),
            subtitle: SelectableText(command),
            trailing: IconButton(
              tooltip: 'Copy command',
              icon: const Icon(Icons.copy),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: command));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('MCP command copied.')),
                  );
                }
              },
            ),
          ),
          if (service.enabled) ...[
            Text(
              'Active connections (${active.length})',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final agent in active)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.hub_outlined),
                title: Text(agent.label),
                trailing: TextButton(
                  onPressed: () => service.revoke(agent),
                  child: const Text('Revoke'),
                ),
              ),
          ],
          const Divider(height: 24),
          const Text(
            'Right-click a folder in the sidebar to share it. For one entry, right-click it and choose Edit entry.',
          ),
        ],
      );
    },
  );
}
