import 'dart:convert';
import 'dart:typed_data';

class McpAccess {
  McpAccess(dynamic data)
    : mode = data?['mode'] as String? ?? 'inherit',
      allowed = data?['allowed'] == true,
      blocked = data?['blocked'] == true;
  final String mode;
  final bool allowed;
  final bool blocked;
}

class VaultEntry {
  McpAccess get mcp => McpAccess(data['mcp']);
  VaultEntry(this.data, {this.customIcon});
  final Uint8List? customIcon;
  int? get iconId => data['icon_id'] as int?;
  String? get customIconUuid => data['custom_icon_uuid'] as String?;
  final Map<String, dynamic> data;
  String get id => data['id']?.toString() ?? '';
  String get title => data['title']?.toString() ?? 'Untitled';
  String get username => data['username']?.toString() ?? '';
  String get password => data['password']?.toString() ?? '';
  String get url => data['url']?.toString() ?? '';
  String get notes => data['notes']?.toString() ?? '';
  String? get groupId => data['group_id']?.toString();
  bool get hasOtp => data['otp'] is Map && data['otp']['configured'] == true;
  bool get otpValid => hasOtp && data['otp']['valid'] == true;
  List<String> get attachmentNames {
    final value = data['attachment_names'];
    return List.unmodifiable(
      value is List ? value.whereType<String>() : <String>[],
    );
  }

  int get attachmentCount {
    final value = data['attachment_count'];
    return value is int && value >= 0 ? value : attachmentNames.length;
  }

  bool get hasAttachments => attachmentCount > 0;
  DateTime? get createdAt => _timestamp('created_at');
  DateTime? get modifiedAt => _timestamp('modified_at');
  DateTime? get expiresAt => _timestamp('expires_at');
  bool get expires => data['expires'] == true;
  int? get sizeBytes {
    final value = data['size_bytes'];
    return value is int && value >= 0 ? value : null;
  }

  String? get backgroundColor {
    final value = data['background_color'];
    return value is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)
        ? value
        : null;
  }

  DateTime? _timestamp(String field) {
    final value = data[field];
    if (value is! String ||
        !RegExp(r'T.*(?:Z|[+-]\d{2}:\d{2})$').hasMatch(value)) {
      return null;
    }
    return DateTime.tryParse(value)?.toUtc();
  }

  bool matches(String query) {
    final needle = query.trim().toLowerCase();
    return [
      title,
      username,
      url,
      notes,
    ].any((value) => value.toLowerCase().contains(needle));
  }
}

class VaultGroup {
  VaultGroup(Map<String, dynamic> data, {this.customIcon})
    : mcp = McpAccess(data['mcp']),
      id = data['id']?.toString() ?? '',
      name = data['name']?.toString() ?? 'Group',
      parentId = data['parent_id']?.toString(),
      iconId = data['icon_id'] as int?,
      customIconUuid = data['custom_icon_uuid'] as String?;
  final Uint8List? customIcon;
  final int? iconId;
  final String? customIconUuid;
  final String id;
  final String name;
  final String? parentId;
  final McpAccess mcp;
}

class Vault {
  factory Vault(Map<String, dynamic> data) {
    // Decode each shared image once. Invalid/oversized artwork falls back to a
    // built-in icon; the core retains all original image data in the KDBX file.
    final icons = <String, Uint8List>{};
    var budget = 8 * 1024 * 1024;
    final rawIcons = data['custom_icons'];
    if (rawIcons is Map) {
      for (final item in rawIcons.entries) {
        final value = item.value;
        if (value is! String || value.length > 1398104) continue;
        try {
          final bytes = base64Decode(value);
          if (bytes.isEmpty ||
              bytes.length > 1024 * 1024 ||
              bytes.length > budget) {
            continue;
          }
          budget -= bytes.length;
          icons[item.key.toString()] = bytes;
        } on FormatException {
          // Malformed artwork must not prevent opening the vault.
        }
      }
    }
    return Vault._(
      data['session_id'] as String?,
      data['name']?.toString() ?? 'My vault',
      data['path']?.toString() ?? '',
      (data['groups'] as List? ?? []).map((g) {
        final group = Map<String, dynamic>.from(g);
        return VaultGroup(group, customIcon: icons[group['custom_icon_uuid']]);
      }).toList(),
      (data['entries'] as List? ?? []).map((e) {
        final entry = Map<String, dynamic>.from(e);
        return VaultEntry(entry, customIcon: icons[entry['custom_icon_uuid']]);
      }).toList(),
    );
  }
  final String? sessionId;
  Vault._(this.sessionId, this.name, this.path, this.groups, this.entries) {
    // Count once per snapshot, using the same direct membership as group selection.
    for (final entry in entries) {
      final id = entry.groupId;
      if (id != null) _groupCounts[id] = (_groupCounts[id] ?? 0) + 1;
    }
  }

  final _groupCounts = <String, int>{};
  int entryCount(String? groupId) =>
      groupId == null ? entries.length : _groupCounts[groupId] ?? 0;

  final String name;
  final String path;
  final List<VaultGroup> groups;
  final List<VaultEntry> entries;
}
