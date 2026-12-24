/// Stable IDs used in desktop preferences; labels can change independently.
enum EntryColumn {
  hasAttachments('Has attachments', 40),
  otp('Has TOTP', 40),
  mcp('MCP', 40),
  title('Title', 220),
  username('Username', 180),
  password('Password', 160),
  url('URL', 240),
  notes('Notes', 220),
  expires('Expires', 180),
  created('Created', 180),
  modified('Modified', 180),
  attachments('Attachments', 220),
  size('Size', 100),
  passwordStrength('Password strength', 40),
  backgroundColor('Background color', 40),
  group('Group', 160),
  groupPath('Group path', 220);

  const EntryColumn(this.label, this.defaultWidth);
  final String label;
  final double defaultWidth;
  bool get iconOnly => switch (this) {
    hasAttachments || otp || mcp || passwordStrength || backgroundColor => true,
    _ => false,
  };
}

/// Desktop presentation only. This model has no entry values or credentials.
/// Hidden columns retain their place in [order]. [widths] contains only manual
/// overrides; an empty map lets the view fit columns to its available width.
class EntryColumnLayout {
  factory EntryColumnLayout({
    Iterable<EntryColumn>? order,
    Iterable<EntryColumn>? visible,
    Map<EntryColumn, num> widths = const {},
  }) {
    final normalizedOrder = <EntryColumn>{
      ...?order,
      ...EntryColumn.values,
    }.toList(growable: false);
    final normalizedVisible = (visible ?? _defaultVisible).toSet();
    if (normalizedVisible.isEmpty) normalizedVisible.add(EntryColumn.title);
    final normalizedWidths = <EntryColumn, double>{};
    for (final entry in widths.entries) {
      if (entry.key.iconOnly) {
        normalizedWidths[entry.key] = entry.key.defaultWidth;
      } else if (entry.value.isFinite) {
        normalizedWidths[entry.key] = entry.value.toDouble().clamp(80, 1200);
      }
    }
    return EntryColumnLayout._(
      List.unmodifiable(normalizedOrder),
      Set.unmodifiable(normalizedVisible),
      Map.unmodifiable(normalizedWidths),
    );
  }

  EntryColumnLayout._(this.order, this.visible, this.widths);

  factory EntryColumnLayout.defaults() => EntryColumnLayout();

  /// Unknown IDs are ignored so settings remain usable after version changes.
  /// Unrecognized versions and malformed top-level values use fresh defaults.
  factory EntryColumnLayout.fromJson(Object? value) {
    if (value is! Map || value['version'] != 1) {
      return EntryColumnLayout.defaults();
    }
    final byId = {for (final column in EntryColumn.values) column.name: column};
    Iterable<EntryColumn>? decodeColumns(Object? raw) {
      if (raw is! List) return null;
      return raw
          .whereType<String>()
          .map((id) => byId[id])
          .whereType<EntryColumn>();
    }

    final widths = <EntryColumn, num>{};
    final rawWidths = value['widths'];
    if (rawWidths is Map) {
      for (final entry in rawWidths.entries) {
        final column = byId[entry.key];
        final width = entry.value;
        if (column != null && width is num && width.isFinite) {
          widths[column] = width;
        }
      }
    }
    final order = decodeColumns(value['order'])?.toList();
    final visible = decodeColumns(value['visible'])?.toSet();
    // Upgrade complete pre-MCP layouts once, preserving manual ordering
    // and future decisions to hide the new column.
    if (order != null &&
        !order.contains(EntryColumn.mcp) &&
        order.toSet().length == EntryColumn.values.length - 1 &&
        visible != null &&
        visible.isNotEmpty) {
      order.insert(order.indexOf(EntryColumn.otp) + 1, EntryColumn.mcp);
      visible.add(EntryColumn.mcp);
    }
    return EntryColumnLayout(order: order, visible: visible, widths: widths);
  }

  static const _defaultVisible = {
    EntryColumn.hasAttachments,
    EntryColumn.otp,
    EntryColumn.mcp,
    EntryColumn.title,
    EntryColumn.username,
    EntryColumn.url,
    EntryColumn.notes,
    EntryColumn.modified,
  };

  final List<EntryColumn> order;
  final Set<EntryColumn> visible;
  final Map<EntryColumn, double> widths;

  EntryColumnLayout copyWith({
    Iterable<EntryColumn>? order,
    Iterable<EntryColumn>? visible,
    Map<EntryColumn, num>? widths,
  }) => EntryColumnLayout(
    order: order ?? this.order,
    visible: visible ?? this.visible,
    widths: widths ?? this.widths,
  );

  Map<String, dynamic> toJson() => {
    'version': 1,
    'order': [for (final column in order) column.name],
    'visible': [
      for (final column in order)
        if (visible.contains(column)) column.name,
    ],
    'widths': {for (final entry in widths.entries) entry.key.name: entry.value},
  };
}
