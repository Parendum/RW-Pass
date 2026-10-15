import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'official_browser_service.dart';
import 'password_text_style.dart';

Future<Map<String, dynamic>?> showBrowserApprovalDialog(
  BuildContext context,
  BrowserApproval approval,
) => showDialog<Map<String, dynamic>>(
  context: context,
  barrierDismissible: true,
  builder: (_) => BrowserApprovalDialog(approval: approval),
);

class BrowserApprovalDialog extends StatefulWidget {
  const BrowserApprovalDialog({super.key, required this.approval});
  final BrowserApproval approval;
  @override
  State<BrowserApprovalDialog> createState() => _BrowserApprovalDialogState();
}

class _BrowserApprovalDialogState extends State<BrowserApprovalDialog> {
  final form = GlobalKey<FormState>();
  late final name = TextEditingController(text: 'Browser');
  late final title = TextEditingController(
    text: metadata['title']?.toString() ?? 'Browser login',
  );
  late final String rootGroupId =
      widget.approval.groups
          .where((group) => group.parentId == null)
          .firstOrNull
          ?.id ??
      '';
  late String groupId =
      widget.approval.groups.any((group) => group.id == metadata['group_id'])
      ? metadata['group_id'] as String
      : rootGroupId;
  late String? selectedEntryId =
      ((metadata['entries'] as List? ?? []).whereType<Map>().firstOrNull?['id'])
          ?.toString();
  Map<String, dynamic> get metadata => widget.approval.data;
  String get kind => metadata['kind'] as String;
  bool get updating => metadata['update'] == true;
  Route<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    widget.approval.active.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    if (!widget.approval.active.value) _changed();
  }

  void _changed() {
    if (widget.approval.active.value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          widget.approval.active.value ||
          _route?.isActive != true) {
        return;
      }
      Navigator.of(context).removeRoute(_route!);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _finish(Map<String, dynamic> value) {
    if (widget.approval.active.value) Navigator.pop(context, value);
  }

  @override
  void dispose() {
    widget.approval.active.removeListener(_changed);
    name.dispose();
    title.dispose();
    super.dispose();
  }

  String _groupLabel(String id) {
    final groups = {
      for (final group in widget.approval.groups) group.id: group,
    };
    final parts = <String>[];
    final seen = <String>{};
    String? current = id;
    while (current != null &&
        groups.containsKey(current) &&
        seen.add(current)) {
      final group = groups[current]!;
      parts.insert(0, group.name);
      current = group.parentId;
    }
    return parts.join(' / ');
  }

  @override
  Widget build(BuildContext context) {
    final entries = (metadata['entries'] as List? ?? [])
        .whereType<Map>()
        .toList();
    final origin = metadata['origin']?.toString();
    final heading = switch (kind) {
      'associate' => 'Connect KeePassXC-Browser?',
      'fill' => 'Allow browser autofill?',
      'save' => updating ? 'Update browser login?' : 'Save browser login?',
      'totp' => 'Share one-time code?',
      'create_group' => 'Create browser group?',
      _ => 'Browser request',
    };
    final button = switch (kind) {
      'associate' => 'Connect browser',
      'save' => updating ? 'Update login' : 'Save login',
      'totp' => 'Share code',
      'create_group' => 'Create group',
      'fill' => 'Fill login',
      _ => 'Allow',
    };
    return AlertDialog(
      key: ValueKey('official-browser-approval-$kind'),
      title: Text(heading),
      scrollable: true,
      content: SizedBox(
        width: 460,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .6,
          ),
          child: SingleChildScrollView(
            child: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Vault: ${metadata['database_name'] ?? 'Current vault'}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (origin != null) ...[
                    const SizedBox(height: 12),
                    const Text('Website'),
                    SelectableText(
                      origin,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ],
                  if (metadata['submit_origin'] != null &&
                      metadata['submit_origin'] != origin) ...[
                    const SizedBox(height: 8),
                    const Text('Form submits to'),
                    SelectableText(metadata['submit_origin'].toString()),
                  ],
                  const SizedBox(height: 16),
                  if (kind == 'associate') ...[
                    const Text(
                      'Connect this extension to your vault. Sharing logins, saving changes and sending one-time codes will still ask for your approval.',
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      key: const ValueKey('browser-connection-name'),
                      controller: name,
                      maxLength: 80,
                      decoration: const InputDecoration(
                        labelText: 'Connection name',
                      ),
                      validator: (value) => value?.trim().isEmpty != false
                          ? 'Enter a connection name.'
                          : null,
                    ),
                  ],
                  if (kind == 'fill') ...[
                    const Text(
                      'Choose the login to share with this website. Its password and current one-time code, if configured, will be shared.',
                    ),
                    const SizedBox(height: 8),
                    if (entries.isEmpty)
                      const Text('No saved logins match this website.'),
                    for (final entry in entries)
                      RadioListTile<String>(
                        key: ValueKey('browser-entry-${entry['id']}'),
                        value: entry['id'].toString(),
                        groupValue: selectedEntryId,
                        secondary: entry['has_totp'] == true
                            ? const Tooltip(
                                message: 'One-time code included',
                                child: Icon(Icons.timer_outlined),
                              )
                            : null,
                        title: Text(entry['title']?.toString() ?? 'Login'),
                        subtitle: Text(entry['username']?.toString() ?? ''),
                        onChanged: (value) =>
                            setState(() => selectedEntryId = value),
                      ),
                  ],
                  if (kind == 'save') ...[
                    if (updating && entries.isNotEmpty)
                      Text(
                        'Update existing login: ${entries.first['title'] ?? 'Login'}',
                      ),
                    TextFormField(
                      key: const ValueKey('browser-login-title'),
                      controller: title,
                      enabled: !updating,
                      maxLength: 200,
                      decoration: const InputDecoration(labelText: 'Title'),
                      validator: (value) => value?.trim().isEmpty != false
                          ? 'Enter a title.'
                          : null,
                    ),
                    const SizedBox(height: 12),
                    const Text('Username'),
                    SelectableText(metadata['username']?.toString() ?? ''),
                    const SizedBox(height: 12),
                    const Text('Password'),
                    Text('••••••••', style: passwordTextStyle),
                    const Text(
                      'The browser’s supplied password stays hidden in this review.',
                      style: TextStyle(fontSize: 12),
                    ),
                    if (!updating) ...[
                      const SizedBox(height: 16),
                      DropdownButtonFormField<String>(
                        key: const ValueKey('browser-login-group'),
                        value: groupId,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Group'),
                        items: [
                          if (rootGroupId.isEmpty)
                            const DropdownMenuItem(
                              value: '',
                              child: Text('Vault root'),
                            ),
                          for (final group in widget.approval.groups)
                            DropdownMenuItem(
                              value: group.id,
                              child: Text(
                                group.id == rootGroupId
                                    ? 'Vault root'
                                    : _groupLabel(group.id),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (value) =>
                            setState(() => groupId = value ?? ''),
                      ),
                    ],
                  ],
                  if (kind == 'totp') ...[
                    for (final entry in entries) ...[
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.timer_outlined),
                        title: Text(entry['title']?.toString() ?? 'Login'),
                        subtitle: Text(entry['username']?.toString() ?? ''),
                      ),
                      if (entry['url'] is String &&
                          (entry['url'] as String).isNotEmpty) ...[
                        const Text('Saved website'),
                        SelectableText(entry['url'] as String),
                        const SizedBox(height: 12),
                      ],
                    ],
                    const Text(
                      'Only a fresh one-time code for this login will be shared.',
                    ),
                  ],
                  if (kind == 'create_group') ...[
                    const Text('The browser would like to create this group:'),
                    const SizedBox(height: 12),
                    Text(
                      metadata['group_name']?.toString() ?? '',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('official-browser-deny'),
          onPressed: () => _finish({'approved': false}),
          child: const Text('Deny'),
        ),
        if (kind != 'fill' || entries.isNotEmpty)
          FilledButton(
            key: const ValueKey('official-browser-approve'),
            onPressed: () {
              if (!form.currentState!.validate()) return;
              _finish({
                'approved': true,
                if (kind == 'fill' && selectedEntryId != null)
                  'entry_ids': [selectedEntryId],
                if (kind == 'associate') 'name': name.text.trim(),
                if (kind == 'save' && !updating) ...{
                  'title': title.text.trim(),
                  'group_id': groupId,
                },
              });
            },
            child: Text(button),
          ),
      ],
    );
  }
}

/// Closes only this approval route when its request/session ends.
class BrowserApprovalLifetime extends StatefulWidget {
  const BrowserApprovalLifetime({
    super.key,
    required this.active,
    required this.child,
  });
  final ValueListenable<bool> active;
  final Widget child;
  @override
  State<BrowserApprovalLifetime> createState() =>
      _BrowserApprovalLifetimeState();
}

class _BrowserApprovalLifetimeState extends State<BrowserApprovalLifetime> {
  Route<dynamic>? route;
  @override
  void initState() {
    super.initState();
    widget.active.addListener(check);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    route = ModalRoute.of(context);
    check();
  }

  void check() {
    if (widget.active.value) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.active.value && route?.isActive == true) {
        Navigator.of(context).removeRoute(route!);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    widget.active.removeListener(check);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
