import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'models.dart';
import 'mcp_service.dart';
import 'vault_controller.dart';
import 'vault_icon.dart';
import 'password_text_style.dart';
import 'otp_widgets.dart';
import 'entry_columns.dart';
import 'entry_count_badge.dart';
import 'entry_column_chooser.dart';

class DesktopVault extends StatefulWidget {
  const DesktopVault({
    super.key,
    required this.controller,
    required this.search,
    required this.onOpen,
    required this.onNewEntry,
    required this.onEdit,
    required this.onDelete,
    required this.onCopy,
    required this.onSaveCopy,
    required this.onGenerator,
    required this.onSettings,
    required this.onNewGroup,
    required this.onManageGroup,
    required this.onSync,
    this.onQuit,
    this.onSetupOtp,
    this.onShowOtp,
    this.onCopyOtp,
    this.onRemoveOtp,
  });
  final VoidCallback? onQuit;
  final VaultController controller;
  final TextEditingController search;
  final VoidCallback onOpen,
      onNewEntry,
      onSaveCopy,
      onGenerator,
      onSettings,
      onNewGroup,
      onSync;
  final ValueChanged<VaultEntry> onEdit, onDelete;
  final ValueChanged<VaultEntry>? onSetupOtp, onShowOtp, onCopyOtp, onRemoveOtp;
  final ValueChanged<String> onCopy, onManageGroup;
  @override
  State<DesktopVault> createState() => _DesktopVaultState();
}

class _DesktopVaultState extends State<DesktopVault> {
  static const bg = Color(0xff252729),
      panel = Color(0xff202224),
      border = Color(0xff414446),
      muted = Color(0xffa5aaad),
      selection = Color(0xff365556);
  final _collapsed = <String>{};
  final _searchFocus = FocusNode(),
      _tableFocus = FocusNode(),
      _treeFocus = FocusNode();
  final _treeViewport = GlobalKey();
  Timer? _expandTimer, _scrollTimer;
  _GroupDrop? _groupDrop;
  String? _hoverGroup;
  Offset? _dragPosition;
  bool _dragging = false;
  final _dragOwner = Object();
  final _treeScroll = ScrollController(),
      _vertical = ScrollController(),
      _horizontal = ScrollController(),
      _propertiesScroll = ScrollController();
  double? _treeWidth, _propertiesHeight;
  EntryColumn _sort = EntryColumn.title;
  Map<EntryColumn, double>? _resizingWidths;
  (EntryColumn, bool)? _columnDrop;
  final _strengths = <String, (String, Map<String, dynamic>)>{};
  int? _strengthSession;
  Object? _strengthOwner;
  (String?, String)? _strengthView;
  bool _strengthScheduled = false;
  bool _ascending = true, _reveal = false;
  String? _selectionId;
  final _entrySelection = <String>{};
  String? _selectionAnchor, _collapseOnClick, _observedCurrent;
  (String, String?, String)? _tableView;
  VaultController get c => widget.controller;
  @override
  void dispose() {
    _strengthOwner = null;
    _strengths.clear();
    _clearGroupDrag(notify: false);
    _treeFocus.dispose();
    _searchFocus.dispose();
    _tableFocus.dispose();
    _treeScroll.dispose();
    _vertical.dispose();
    _horizontal.dispose();
    _propertiesScroll.dispose();
    super.dispose();
  }

  List<VaultEntry> get entries {
    final result = [...c.filteredEntries];
    result.sort((a, b) {
      final order = _compareColumn(a, b, _sort);
      return (order == 0 ? a.id.compareTo(b.id) : order) *
          (_ascending ? 1 : -1);
    });
    return result;
  }

  VaultEntry? get _singleEntry {
    if (_entrySelection.length != 1) return null;
    final id = _entrySelection.single;
    for (final entry in c.filteredEntries) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  void _selectEntry(
    VaultEntry entry, {
    bool range = false,
    bool toggle = false,
    bool deferCollapse = false,
  }) {
    final rows = entries;
    final anchor = _selectionAnchor ?? c.selectedId ?? entry.id;
    if (range) {
      final from = rows.indexWhere((e) => e.id == anchor);
      final to = rows.indexWhere((e) => e.id == entry.id);
      if (!toggle) _entrySelection.clear();
      if (from >= 0 && to >= 0) {
        _entrySelection.addAll(
          rows
              .sublist(math.min(from, to), math.max(from, to) + 1)
              .map((e) => e.id),
        );
      } else {
        _entrySelection.add(entry.id);
      }
      _selectionAnchor = anchor;
    } else if (toggle) {
      if (!_entrySelection.remove(entry.id)) _entrySelection.add(entry.id);
      _selectionAnchor = entry.id;
    } else if (deferCollapse &&
        _entrySelection.contains(entry.id) &&
        _entrySelection.length > 1) {
      // Keep selected rows together until a simple click, rather than a drag,
      // releases. Desktop item views follow the same selection behavior.
      _collapseOnClick = entry.id;
      _selectionAnchor = entry.id;
    } else {
      _entrySelection
        ..clear()
        ..add(entry.id);
      _selectionAnchor = entry.id;
    }
    _setCurrent(_entrySelection.isEmpty ? null : entry.id);
  }

  void _setCurrent(String? id) {
    _observedCurrent = id;
    c.select(id);
  }

  void _entryPointerDown(VaultEntry entry, PointerDownEvent event) {
    if (event.buttons != kPrimaryButton || c.readsBlocked) return;
    _tableFocus.requestFocus();
    _collapseOnClick = null;
    _selectEntry(
      entry,
      range: HardwareKeyboard.instance.isShiftPressed,
      toggle:
          HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isMetaPressed,
      deferCollapse: true,
    );
  }

  void _entryPointerUp(VaultEntry entry) {
    if (!_dragging && _collapseOnClick == entry.id) {
      setState(
        () => _entrySelection
          ..clear()
          ..add(entry.id),
      );
    }
    _collapseOnClick = null;
  }

  Widget _entryDraggable(
    VaultEntry entry,
    List<VaultEntry> selected,
    Widget child,
  ) {
    if (c.busy) return child;
    final moving = _entrySelection.contains(entry.id) ? selected : [entry];
    return Draggable<_EntryDrag>(
      key: ValueKey('entry-drag-${entry.id}'),
      data: _EntryDrag(
        List.unmodifiable(moving.map((e) => e.id)),
        c.vault!.path,
        _dragOwner,
      ),
      dragAnchorStrategy: pointerDragAnchorStrategy,
      maxSimultaneousDrags: 1,
      allowedButtonsFilter: (buttons) => buttons == kPrimaryButton,
      onDragStarted: () {
        _dragging = true;
        _collapseOnClick = null;
        _tableFocus.requestFocus();
      },
      onDragUpdate: (details) => _dragPosition = details.globalPosition,
      onDragEnd: (_) => _clearGroupDrag(),
      onDraggableCanceled: (_, _) => _clearGroupDrag(),
      feedback: Material(
        key: const ValueKey('entry-drag-preview'),
        color: selection,
        elevation: 4,
        child: SizedBox(
          width: 240,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final e in moving.take(4))
                  SizedBox(
                    height: 24,
                    child: Row(
                      children: [
                        VaultIcon(
                          iconId: e.iconId,
                          customIcon: e.customIcon,
                          size: 16,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            e.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (moving.length > 4)
                  Text(
                    '+ ${moving.length - 4} entries',
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
              ],
            ),
          ),
        ),
      ),
      child: child,
    );
  }

  void selectGroup(String? id) {
    widget.search.clear();
    c.selectGroup(id);
  }

  void focusSearch() {
    _searchFocus.requestFocus();
    widget.search.selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.search.text.length,
    );
  }

  KeyEventResult tableKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final rows = entries;
    if (rows.isEmpty) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.keyA &&
        (HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed)) {
      setState(
        () => _entrySelection
          ..clear()
          ..addAll(rows.map((e) => e.id)),
      );
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter &&
        _singleEntry != null &&
        !c.busy) {
      widget.onEdit(_singleEntry!);
      return KeyEventResult.handled;
    }
    final down = event.logicalKey == LogicalKeyboardKey.arrowDown,
        up = event.logicalKey == LogicalKeyboardKey.arrowUp;
    if (!down && !up) return KeyEventResult.ignored;
    final current = rows.indexWhere((e) => e.id == c.selectedId);
    final next = (current < 0 ? 0 : current + (down ? 1 : -1)).clamp(
      0,
      rows.length - 1,
    );
    _selectEntry(rows[next], range: HardwareKeyboard.instance.isShiftPressed);
    if (_vertical.hasClients) {
      final p = _vertical.position;
      final top = next * 30.0;
      final target = top < p.pixels
          ? top
          : top + 30 > p.pixels + p.viewportDimension
          ? top + 30 - p.viewportDimension
          : p.pixels;
      _vertical.jumpTo(target.clamp(0, p.maxScrollExtent));
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) {
      if (c.busy || c.vault == null) _clearGroupDrag(notify: false);
      if (c.vault == null) {
        _reveal = false;
        _selectionId = null;
        _entrySelection.clear();
        _selectionAnchor = null;
        _observedCurrent = null;
        _tableView = null;
        return const SizedBox.shrink();
      }
      _prepareStrengths();
      final visibleIds = c.filteredEntries.map((e) => e.id).toSet();
      final view = (c.vault!.path, c.groupId, c.query);
      final changedView = _tableView != null && _tableView != view;
      if (_tableView != view || _observedCurrent != c.selectedId) {
        _entrySelection.clear();
        _selectionAnchor = null;
        _collapseOnClick = null;
        if (!changedView &&
            c.selectedId != null &&
            visibleIds.contains(c.selectedId)) {
          _entrySelection.add(c.selectedId!);
        }
        _tableView = view;
        _observedCurrent = c.selectedId;
      }
      _entrySelection.removeWhere((id) => !visibleIds.contains(id));
      if (_selectionAnchor != null && !visibleIds.contains(_selectionAnchor)) {
        _selectionAnchor = null;
      }
      final current = '${c.vault!.path}:${_singleEntry?.id}';
      if (_entrySelection.length != 1) _reveal = false;
      if (current != _selectionId) {
        _selectionId = current;
        _reveal = false;
      }
      final theme = ThemeData.dark(useMaterial3: false).copyWith(
        scaffoldBackgroundColor: bg,
        canvasColor: panel,
        dividerColor: border,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xff72b7ae),
          secondary: Color(0xff72b7ae),
          surface: panel,
          onSurface: Color(0xffe1e3e4),
        ),
        visualDensity: VisualDensity.compact,
        popupMenuTheme: const PopupMenuThemeData(
          color: Color(0xff303335),
          textStyle: TextStyle(fontSize: 12, color: Color(0xffe1e3e4)),
        ),
      );
      return Theme(
        data: theme,
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyT, control: true):
                _copySelectedOtp,
            const SingleActivator(LogicalKeyboardKey.keyT, meta: true):
                _copySelectedOtp,
            const SingleActivator(
              LogicalKeyboardKey.keyT,
              control: true,
              shift: true,
            ): _showSelectedOtp,
            const SingleActivator(
              LogicalKeyboardKey.keyT,
              meta: true,
              shift: true,
            ): _showSelectedOtp,
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                focusSearch,
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                focusSearch,
            const SingleActivator(LogicalKeyboardKey.keyN, control: true): () {
              if (!c.busy) widget.onNewEntry();
            },
            const SingleActivator(LogicalKeyboardKey.keyN, meta: true): () {
              if (!c.busy) widget.onNewEntry();
            },
          },
          child: Material(
            color: bg,
            child: Column(
              children: [
                menus(),
                toolbar(),
                const Divider(height: 1, thickness: 1),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final maxTree = math.max(
                        140.0,
                        math.min(480.0, box.maxWidth - 360),
                      );
                      final tw = (_treeWidth ?? c.desktopTreeWidth).clamp(
                        140.0,
                        maxTree,
                      );
                      final maxProps = math.max(100.0, box.maxHeight - 120);
                      final ph =
                          (_propertiesHeight ?? c.desktopPropertiesHeight)
                              .clamp(100.0, maxProps);
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(width: tw, child: tree()),
                          divider(
                            const ValueKey('tree-divider'),
                            true,
                            (delta) => setState(
                              () => _treeWidth = (tw + delta).clamp(
                                140.0,
                                maxTree,
                              ),
                            ),
                            () => c.setDesktopPaneSizes(
                              treeWidth: (_treeWidth ?? tw).clamp(
                                140.0,
                                maxTree,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Column(
                              children: [
                                Expanded(child: table()),
                                divider(
                                  const ValueKey('properties-divider'),
                                  false,
                                  (delta) => setState(
                                    () => _propertiesHeight = (ph - delta)
                                        .clamp(100.0, maxProps),
                                  ),
                                  () => c.setDesktopPaneSizes(
                                    propertiesHeight: (_propertiesHeight ?? ph)
                                        .clamp(100.0, maxProps),
                                  ),
                                ),
                                SizedBox(height: ph, child: properties()),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                status(),
              ],
            ),
          ),
        ),
      );
    },
  );
  Widget divider(
    Key key,
    bool vertical,
    ValueChanged<double> update,
    VoidCallback end,
  ) => MouseRegion(
    cursor: vertical
        ? SystemMouseCursors.resizeColumn
        : SystemMouseCursors.resizeRow,
    child: GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragUpdate: vertical ? (d) => update(d.delta.dx) : null,
      onHorizontalDragEnd: vertical ? (_) => end() : null,
      onVerticalDragUpdate: !vertical ? (d) => update(d.delta.dy) : null,
      onVerticalDragEnd: !vertical ? (_) => end() : null,
      child: Container(
        width: vertical ? 6 : double.infinity,
        height: vertical ? double.infinity : 6,
        color: border,
        alignment: Alignment.center,
        child: Container(
          width: vertical ? 1 : 30,
          height: vertical ? 30 : 1,
          color: const Color(0xff727779),
        ),
      ),
    ),
  );
  Widget button(
    IconData icon,
    String tooltip,
    VoidCallback? run, {
    bool readOnly = false,
  }) => SizedBox(
    width: 30,
    height: 30,
    child: IconButton(
      tooltip: tooltip,
      onPressed: (readOnly ? c.readsBlocked : c.busy) && tooltip != 'Lock vault'
          ? null
          : run,
      icon: Icon(icon, size: 18),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 30, height: 30),
      splashRadius: 16,
    ),
  );
  Widget menu(String label, List<_Action> actions) => PopupMenuButton<_Action>(
    tooltip: '$label menu',
    enabled: !c.busy,
    onSelected: (a) {
      if (!c.busy) a.run?.call();
    },
    itemBuilder: (_) => [
      for (final a in actions)
        PopupMenuItem(
          value: a,
          enabled: a.run != null,
          height: 30,
          child: Text(a.label),
        ),
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Text(label, style: const TextStyle(fontSize: 12)),
    ),
  );
  Widget menus() {
    final e = _singleEntry;
    return SizedBox(
      height: 26,
      child: Row(
        children: [
          menu('File', [
            _Action('Open vault…', widget.onOpen),
            _Action('Save an encrypted copy…', widget.onSaveCopy),
            _Action('Lock vault', () => c.lock()),
            if (widget.onQuit != null) _Action('Quit', widget.onQuit!),
          ]),
          menu('Entry', [
            _Action('New entry', widget.onNewEntry),
            _Action('Edit entry', e == null ? null : () => widget.onEdit(e)),
            _Action(
              'Delete entry',
              e == null ? null : () => widget.onDelete(e),
            ),
            _Action(
              'Copy username',
              e == null ? null : () => widget.onCopy(e.username),
            ),
            _Action(
              'Copy password',
              e == null ? null : () => widget.onCopy(e.password),
            ),
            _Action('Copy URL', e == null ? null : () => widget.onCopy(e.url)),
            ..._otpActions(e),
          ]),
          menu('Group', [
            _Action('New group', widget.onNewGroup),
            if (hasChildren(c.groupId)) ...[
              _Action('Sort A–Z', () => sortGroup(c.groupId!, false)),
              _Action('Sort Z–A', () => sortGroup(c.groupId!, true)),
            ],
            _Action(
              'Rename group…',
              c.groupId == null ? null : () => widget.onManageGroup('rename'),
            ),
            _Action(
              'Delete group…',
              c.groupId == null ? null : () => widget.onManageGroup('delete'),
            ),
          ]),
          menu('View', [
            _Action('Columns…', _configureColumns),
            _Action('Fit columns to window', _fitColumns),
            _Action('Fit columns to contents', _fitContents),
            _Action('Reset columns to defaults', _resetColumns),
          ]),
          menu('Tools', [
            _Action('Password generator', widget.onGenerator),
            _Action('Settings', widget.onSettings),
            if (c.hasSftpConnection)
              _Action('Synchronize vault', widget.onSync),
          ]),
        ],
      ),
    );
  }

  Widget toolbar() {
    final e = _singleEntry;
    return SizedBox(
      height: 40,
      child: LayoutBuilder(
        builder: (context, box) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: Row(
              children: [
                SizedBox(
                  // Fit every action when space permits, reserving search
                  // space and keeping the lock control outside the scroller.
                  // Base: ten 30px buttons + two 7px gaps. Reserve 160px
                  // search + 30px lock + 8px gap + 10px outer padding.
                  width: math.min(
                    314.0 +
                        (widget.onCopyOtp != null ? 30 : 0) +
                        (c.hasSftpConnection ? 30 : 0),
                    math.max(0.0, box.maxWidth - 208),
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        button(
                          Icons.folder_open_outlined,
                          'Open vault',
                          widget.onOpen,
                        ),
                        button(
                          Icons.save_outlined,
                          'Save an encrypted copy',
                          widget.onSaveCopy,
                        ),
                        const SizedBox(width: 7),
                        button(Icons.add, 'New entry', widget.onNewEntry),
                        button(
                          Icons.edit_outlined,
                          'Edit entry',
                          e == null ? null : () => widget.onEdit(e),
                        ),
                        button(
                          Icons.delete_outline,
                          'Delete entry',
                          e == null ? null : () => widget.onDelete(e),
                        ),
                        button(
                          Icons.create_new_folder_outlined,
                          'New group',
                          widget.onNewGroup,
                        ),
                        const SizedBox(width: 7),
                        button(
                          Icons.person_outline,
                          'Copy username',
                          e == null ? null : () => widget.onCopy(e.username),
                          readOnly: true,
                        ),
                        button(
                          Icons.key_outlined,
                          'Copy password',
                          e == null ? null : () => widget.onCopy(e.password),
                          readOnly: true,
                        ),
                        if (widget.onCopyOtp != null)
                          button(
                            Icons.access_time,
                            'Copy TOTP (Ctrl+T)',
                            e == null ? null : () => widget.onCopyOtp!(e),
                            readOnly: e?.otpValid == true,
                          ),
                        button(
                          Icons.password_outlined,
                          'Password generator',
                          widget.onGenerator,
                        ),
                        button(Icons.tune, 'Settings', widget.onSettings),
                        if (c.hasSftpConnection)
                          button(
                            Icons.sync_rounded,
                            'Synchronize vault',
                            widget.onSync,
                          ),
                      ],
                    ),
                  ),
                ),
                button(Icons.lock_outline, 'Lock vault', () => c.lock()),
                const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: 28,
                    child: TextField(
                      controller: widget.search,
                      focusNode: _searchFocus,
                      onChanged: c.search,
                      style: const TextStyle(fontSize: 12),
                      decoration: InputDecoration(
                        hintText: 'Search entries',
                        isDense: true,
                        filled: true,
                        fillColor: panel,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        prefixIcon: const Icon(Icons.search, size: 16),
                        prefixIconConstraints: const BoxConstraints.tightFor(
                          width: 30,
                          height: 26,
                        ),
                        suffixIcon: widget.search.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Clear search',
                                icon: const Icon(Icons.close, size: 14),
                                padding: EdgeInsets.zero,
                                onPressed: () {
                                  widget.search.clear();
                                  c.search('');
                                  _searchFocus.requestFocus();
                                },
                              ),
                        suffixIconConstraints: const BoxConstraints.tightFor(
                          width: 26,
                          height: 26,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(2),
                          borderSide: const BorderSide(color: border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(2),
                          borderSide: const BorderSide(color: border),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  List<_TreeRow> groupRows() {
    final groups = c.vault!.groups,
        byId = {for (final g in c.vault!.groups) g.id: g};
    final children = <String, List<VaultGroup>>{};
    for (final g in groups) {
      if (g.parentId != null) {
        children.putIfAbsent(g.parentId!, () => []).add(g);
      }
    }
    final visited = <String>{}, result = <_TreeRow>[];
    void visit(VaultGroup g, int depth, Set<String> path, bool visible) {
      if (path.contains(g.id) || !visited.add(g.id)) return;
      final nested = children[g.id] ?? const <VaultGroup>[];
      if (visible) result.add(_TreeRow(g, depth, nested.isNotEmpty));
      for (final child in nested) {
        visit(child, depth + 1, {
          ...path,
          g.id,
        }, visible && !_collapsed.contains(g.id));
      }
    }

    for (final g in groups) {
      if (g.parentId == null ||
          !byId.containsKey(g.parentId) ||
          g.parentId == g.id) {
        visit(g, 0, {}, true);
      }
    }
    for (final g in groups) {
      if (!visited.contains(g.id)) visit(g, 0, {}, true);
    }
    return result;
  }

  bool hasChildren(String? id) =>
      id != null && c.vault?.groups.any((g) => g.parentId == id) == true;

  Future<void> sortGroup(String id, bool descending) async {
    if (c.busy || c.vault == null || !hasChildren(id)) return;
    final path = c.vault!.path;
    final success = await c.sortGroups(id, descending: descending);
    if (!success) _showGroupError(path);
  }

  void _showGroupError(String path) {
    if (!mounted || c.vault?.path != path || c.error == null) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(c.error!)));
  }

  KeyEventResult treeKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        !HardwareKeyboard.instance.isControlPressed ||
        c.busy ||
        c.vault == null ||
        c.groupId == null) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
        event.logicalKey == LogicalKeyboardKey.arrowUp) {
      unawaited(
        sortGroup(c.groupId!, event.logicalKey == LogicalKeyboardKey.arrowUp),
      );
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _clearGroupDrag({bool notify = true}) {
    _expandTimer?.cancel();
    _scrollTimer?.cancel();
    _expandTimer = _scrollTimer = null;
    _hoverGroup = null;
    _dragPosition = null;
    _dragging = false;
    if (_groupDrop != null) {
      if (notify && mounted) {
        setState(() => _groupDrop = null);
      } else {
        _groupDrop = null;
      }
    }
  }

  _GroupDrop? _dropFor(
    _VaultDrag source,
    VaultGroup target,
    Offset point,
    BuildContext rowContext,
  ) {
    if (!_dragging ||
        !identical(source.owner, _dragOwner) ||
        c.busy ||
        c.vault == null ||
        source.path != c.vault!.path) {
      return null;
    }
    final box = rowContext.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final local = box.globalToLocal(point);
    if (local.dx < 0 ||
        local.dx > box.size.width ||
        local.dy < 0 ||
        local.dy > box.size.height) {
      return null;
    }
    final y = local.dy;
    final zone = y < 7
        ? -1
        : y > box.size.height - 7
        ? 1
        : 0;
    final String parent;
    int? index;
    if (zone == 0) {
      parent = target.id;
    } else {
      if (source is _EntryDrag || target.parentId == null) {
        return null; // Entry drops are on groups; the root has no siblings.
      }
      parent = target.parentId!;
      final siblings = c.vault!.groups
          .where((g) => g.parentId == parent)
          .toList();
      index =
          siblings.indexWhere((g) => g.id == target.id) + (zone > 0 ? 1 : 0);
    }
    if (source is _EntryDrag) {
      if (!c.canMoveEntries(source.ids, parent)) return null;
    } else if (source is _GroupDrag) {
      if (!c.canMoveGroup(source.id, parent, index: index)) return null;
    } else {
      return null;
    }
    return _GroupDrop(
      target.id,
      parent,
      index,
      zone,
      entry: source is _EntryDrag,
    );
  }

  bool _canTarget(
    _VaultDrag source,
    VaultGroup target,
    BuildContext rowContext,
  ) {
    final box = rowContext.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return false;
    // Flutter decides candidate membership only when entering a row. Keep it
    // eligible if any zone is valid so an invalid edge can become a valid center.
    return [2.0, box.size.height / 2, box.size.height - 2].any(
      (y) =>
          _dropFor(
            source,
            target,
            box.localToGlobal(Offset(box.size.width / 2, y)),
            rowContext,
          ) !=
          null,
    );
  }

  void _hoverDrop(
    _VaultDrag source,
    VaultGroup target,
    Offset point,
    BuildContext rowContext,
  ) {
    final next = _dropFor(source, target, point, rowContext);
    _dragPosition = point;
    if (_groupDrop != next) setState(() => _groupDrop = next);
    final hover = next?.zone == 0 ? target.id : null;
    if (_hoverGroup != hover) {
      _expandTimer?.cancel();
      _hoverGroup = hover;
      if (hover != null && _collapsed.contains(hover)) {
        _expandTimer = Timer(const Duration(milliseconds: 500), () {
          if (mounted &&
              !c.busy &&
              c.vault?.path == source.path &&
              _hoverGroup == hover &&
              _dragging) {
            setState(() => _collapsed.remove(hover));
          }
        });
      }
    }
    _scrollTimer ??= Timer.periodic(const Duration(milliseconds: 40), (_) {
      if (!mounted ||
          !_dragging ||
          c.busy ||
          c.vault == null ||
          _dragPosition == null ||
          !_treeScroll.hasClients) {
        return;
      }
      final box =
          _treeViewport.currentContext?.findRenderObject() as RenderBox?;
      if (box == null) return;
      final local = box.globalToLocal(_dragPosition!);
      if (local.dx < 0 ||
          local.dx > box.size.width ||
          local.dy < 0 ||
          local.dy > box.size.height) {
        return;
      }
      final y = local.dy;
      final delta = y < 28
          ? -7.0
          : y > box.size.height - 28
          ? 7.0
          : 0.0;
      if (delta != 0) {
        final position = _treeScroll.position;
        if (_groupDrop != null) setState(() => _groupDrop = null);
        _treeScroll.jumpTo(
          (position.pixels + delta).clamp(0, position.maxScrollExtent),
        );
      }
    });
  }

  Future<void> _acceptDrop(
    _VaultDrag source,
    VaultGroup target,
    Offset point,
    BuildContext rowContext,
  ) async {
    final drop = _dropFor(source, target, point, rowContext);
    _clearGroupDrag();
    if (drop == null) return;
    final success = source is _EntryDrag
        ? await c.moveEntries(source.ids, drop.parent)
        : await c.moveGroup(
            (source as _GroupDrag).id,
            drop.parent,
            index: drop.index,
          );
    if (!success) _showGroupError(source.path);
  }

  Widget groupRow(_TreeRow row) => Builder(
    builder: (rowContext) {
      final group = row.group;
      final content = treeItem(
        key: ValueKey('group-${group.id}'),
        title: group.name,
        groupId: group.id,
        mcp: group.mcp,
        depth: row.depth + 1,
        icon: VaultIcon(
          iconId: group.iconId,
          customIcon: group.customIcon,
          group: true,
          size: 17,
          color: muted,
        ),
        toggle: row.children
            ? IconButton(
                key: ValueKey('group-toggle-${group.id}'),
                tooltip:
                    '${_collapsed.contains(group.id) ? 'Expand' : 'Collapse'} ${group.name}',
                icon: Icon(
                  _collapsed.contains(group.id)
                      ? Icons.chevron_right
                      : Icons.expand_more,
                  size: 15,
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 18,
                  height: 26,
                ),
                onPressed: () => setState(() {
                  if (!_collapsed.remove(group.id)) _collapsed.add(group.id);
                }),
              )
            : null,
        tap: () {
          _treeFocus.requestFocus();
          selectGroup(group.id);
        },
        contextMenu: (point) {
          _treeFocus.requestFocus();
          groupMenu(group, point);
        },
      );
      Widget target = DragTarget<_VaultDrag>(
        key: ValueKey('group-drop-target-${group.id}'),
        onWillAcceptWithDetails: (details) =>
            _canTarget(details.data, group, rowContext),
        onMove: (details) =>
            _hoverDrop(details.data, group, details.offset, rowContext),
        onLeave: (_) {
          if (_groupDrop?.target == group.id || _hoverGroup == group.id) {
            _expandTimer?.cancel();
            _hoverGroup = null;
            setState(() => _groupDrop = null);
          }
        },
        onAcceptWithDetails: (details) => unawaited(
          _acceptDrop(details.data, group, details.offset, rowContext),
        ),
        builder: (context, accepted, rejected) {
          final cue = _groupDrop?.target == group.id ? _groupDrop : null;
          return Stack(
            children: [
              content,
              if (cue != null)
                Positioned(
                  top: cue.zone <= 0 ? 0 : null,
                  bottom: cue.zone >= 0 ? 0 : null,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Container(
                      key: ValueKey(
                        '${cue.entry ? 'entry' : 'group'}-drop-${cue.zone < 0
                            ? 'before'
                            : cue.zone > 0
                            ? 'after'
                            : 'inside'}-${group.id}',
                      ),
                      height: cue.zone == 0 ? 29 : 2,
                      decoration: BoxDecoration(
                        color: cue.zone == 0
                            ? const Color(0x2272b7ae)
                            : const Color(0xff72b7ae),
                        border: cue.zone == 0
                            ? Border.all(color: const Color(0xff72b7ae))
                            : null,
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      );
      if (group.parentId != null && !c.busy) {
        target = Draggable<_GroupDrag>(
          key: ValueKey('group-drag-${group.id}'),
          data: _GroupDrag(group.id, c.vault!.path, _dragOwner),
          dragAnchorStrategy: pointerDragAnchorStrategy,
          maxSimultaneousDrags: 1,
          allowedButtonsFilter: (buttons) => buttons == kPrimaryButton,
          onDragUpdate: (details) => _dragPosition = details.globalPosition,
          onDragStarted: () {
            _dragging = true;
            _treeFocus.requestFocus();
          },
          onDragEnd: (_) => _clearGroupDrag(),
          onDraggableCanceled: (_, _) => _clearGroupDrag(),
          feedback: Material(
            color: selection,
            elevation: 4,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(
                group.name,
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          ),
          child: target,
        );
      }
      return target;
    },
  );

  Widget tree() => ColoredBox(
    key: const ValueKey('desktop-tree'),
    color: panel,
    child: Focus(
      focusNode: _treeFocus,
      onKeyEvent: treeKey,
      child: SizedBox(
        key: _treeViewport,
        child: Scrollbar(
          controller: _treeScroll,
          thumbVisibility: true,
          child: ListView(
            controller: _treeScroll,
            padding: const EdgeInsets.symmetric(vertical: 4),
            children: [
              treeItem(
                title: 'All entries',
                groupId: null,
                icon: const Icon(
                  Icons.storage_outlined,
                  size: 17,
                  color: muted,
                ),
                tap: () {
                  _treeFocus.requestFocus();
                  selectGroup(null);
                },
              ),
              for (final row in groupRows()) groupRow(row),
            ],
          ),
        ),
      ),
    ),
  );
  Widget treeItem({
    Key? key,
    required String title,
    required String? groupId,
    required Widget icon,
    required VoidCallback tap,
    int depth = 0,
    Widget? toggle,
    McpAccess? mcp,
    ValueChanged<Offset>? contextMenu,
  }) => GestureDetector(
    key: key,
    onSecondaryTapDown: contextMenu == null
        ? null
        : (details) => contextMenu(details.globalPosition),
    child: Material(
      color: c.groupId == groupId ? selection : Colors.transparent,
      child: InkWell(
        onTap: tap,
        child: SizedBox(
          height: 29,
          child: LayoutBuilder(
            builder: (context, box) {
              // Preserve room for the name and badge in a narrow tree.
              final available = math.max(
                5.0,
                box.maxWidth - (mcp?.allowed == true ? 136 : 116),
              );
              final indentation = math.min(
                5 + depth * (available / 4).clamp(5.0, 13.0),
                available,
              );
              return Padding(
                padding: EdgeInsets.only(left: indentation, right: 12),
                child: Row(
                  children: [
                    SizedBox(
                      width: depth == 0 && box.maxWidth < 160 ? 8 : 18,
                      child: toggle,
                    ),
                    icon,
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (mcp != null && mcp.allowed) ...[
                      _mcpIcon(mcp, 'group-mcp-$groupId'),
                      const SizedBox(width: 5),
                    ],
                    EntryCountBadge(
                      c.vault!.entryCount(groupId),
                      selected: c.groupId == groupId,
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
  Widget cell(String value) => Text(
    value,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(fontSize: 12),
  );
  List<EntryColumn> get _visibleColumns => c.entryColumnLayout.order
      .where(c.entryColumnLayout.visible.contains)
      .toList();

  void _prepareStrengths() {
    if (_strengthSession != c.sessionRevision) {
      _strengthSession = c.sessionRevision;
      _strengthOwner = null;
      _strengths.clear();
    }
    final view = (c.groupId, c.query);
    if (_strengthView != view) {
      _strengthView = view;
      _strengthOwner = null;
    }
    final current = {for (final entry in c.vault!.entries) entry.id: entry};
    _strengths.removeWhere((id, value) => current[id]?.password != value.$1);
    if (!c.entryColumnLayout.visible.contains(EntryColumn.passwordStrength)) {
      _strengthOwner = null;
      return;
    }
    if (_strengthOwner != null || _strengthScheduled || c.busy) return;
    if (!c.filteredEntries.any((entry) => !_strengths.containsKey(entry.id))) {
      return;
    }
    _strengthScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _strengthScheduled = false;
      if (mounted) unawaited(_loadStrengths());
    });
  }

  Future<void> _loadStrengths() async {
    if (_strengthOwner != null ||
        c.vault == null ||
        c.busy ||
        !c.entryColumnLayout.visible.contains(EntryColumn.passwordStrength)) {
      return;
    }
    final owner = Object();
    final session = c.sessionRevision;
    _strengthOwner = owner;
    bool active() =>
        mounted &&
        identical(_strengthOwner, owner) &&
        session == c.sessionRevision &&
        c.vault != null &&
        c.entryColumnLayout.visible.contains(EntryColumn.passwordStrength);
    var updates = 0;
    try {
      // One request at a time keeps a lock from waiting behind a whole vault.
      for (final entry in c.filteredEntries) {
        if (!active() || c.busy) break;
        if (_strengths[entry.id]?.$1 == entry.password) continue;
        Map<String, dynamic> result;
        try {
          result = entry.password.isEmpty
              ? {'empty': true}
              : await c.entryStrength(entry.id, session);
        } catch (_) {
          result = {'error': true};
        }
        if (!active()) return;
        final current = c.vault!.entries.where((value) => value.id == entry.id);
        if (current.isEmpty || current.first.password != entry.password) {
          continue;
        }
        _strengths[entry.id] = (entry.password, result);
        if (++updates == 1 || updates % 16 == 0) setState(() {});
      }
    } finally {
      if (mounted && identical(_strengthOwner, owner)) {
        setState(() => _strengthOwner = null);
      }
    }
  }

  String _formatDate(DateTime? value) {
    if (value == null) return '—';
    final local = value.toLocal();
    final formats = MaterialLocalizations.of(context);
    return '${formats.formatCompactDate(local)} ${formats.formatTimeOfDay(TimeOfDay.fromDateTime(local), alwaysUse24HourFormat: true)}';
  }

  String _formatSize(int? bytes) {
    if (bytes == null) return '—';
    var size = bytes.toDouble();
    var unit = 0;
    const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
    while (size >= 1024 && unit < units.length - 1) {
      size /= 1024;
      unit++;
    }
    return '${unit == 0 ? bytes : size.toStringAsFixed(2)} ${units[unit]}';
  }

  int _compareColumn(VaultEntry a, VaultEntry b, EntryColumn column) {
    int dates(DateTime? x, DateTime? y) {
      if (x == null) return y == null ? 0 : 1;
      if (y == null) return -1;
      return x.compareTo(y);
    }

    double bits(VaultEntry entry) {
      final value = _strengths[entry.id]?.$2['entropy_bits'];
      return value is num && value.isFinite ? value.toDouble() : -1;
    }

    return switch (column) {
      EntryColumn.size => (a.sizeBytes ?? -1).compareTo(b.sizeBytes ?? -1),
      EntryColumn.created => dates(a.createdAt, b.createdAt),
      EntryColumn.modified => dates(a.modifiedAt, b.modifiedAt),
      EntryColumn.expires => dates(
        a.expires ? a.expiresAt : null,
        b.expires ? b.expiresAt : null,
      ),
      EntryColumn.passwordStrength => bits(a).compareTo(bits(b)),
      _ => _columnValue(
        a,
        column,
      ).toLowerCase().compareTo(_columnValue(b, column).toLowerCase()),
    };
  }

  void _fitContents() {
    final widths = {...c.entryColumnLayout.widths};
    for (final column in _visibleColumns) {
      if (column.iconOnly) {
        widths[column] = column.defaultWidth;
        continue;
      }
      final painter = TextPainter(
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      );
      final style = column == EntryColumn.password
          ? passwordTextStyle.copyWith(fontSize: 13)
          : const TextStyle(fontSize: 12);
      double measure(String value) {
        // Bound pathological fields while sizing the text actually displayed.
        if (value.length > 512) value = value.substring(0, 512);
        painter.text = TextSpan(text: value, style: style);
        painter.layout();
        return painter.width;
      }

      var width = measure(column.label) + 34; // sort arrow and resize handle
      for (final entry in c.filteredEntries) {
        final content =
            measure(_columnValue(entry, column)) +
            (column == EntryColumn.title ? 39 : 20);
        width = math.max(width, content);
        if (width >= 600) break;
      }
      painter.dispose();
      widths[column] = width.clamp(80, 600).toDouble();
    }
    _setColumns(c.entryColumnLayout.copyWith(widths: widths));
  }

  Widget _strengthCell(VaultEntry entry) {
    final result = _strengths[entry.id]?.$2;
    if (entry.password.isEmpty ||
        result?['empty'] == true ||
        result?['excluded'] == true) {
      return const SizedBox.shrink();
    }
    final bits = result?['entropy_bits'];
    final known = bits is num && bits.isFinite;
    final quality = known
        ? result!['quality']?.toString() ?? 'Unknown'
        : 'Unknown';
    final color = !known
        ? muted
        : bits < 40
        ? Colors.redAccent
        : bits < 75
        ? Colors.orangeAccent
        : const Color(0xff72b7ae);
    return Tooltip(
      message: result == null
          ? 'Calculating password strength…'
          : known
          ? '$quality · ${bits.toStringAsFixed(2)} bit'
          : 'Password strength unavailable',
      child: Icon(
        known
            ? (bits < 75 ? Icons.lock_open : Icons.lock_outline)
            : Icons.help_outline,
        key: ValueKey('entry-strength-${entry.id}'),
        size: 16,
        color: color,
        semanticLabel: 'Password strength: $quality',
      ),
    );
  }

  String _groupPath(VaultEntry entry, {bool full = false}) {
    final groups = {for (final group in c.vault!.groups) group.id: group};
    final parts = <String>[];
    final seen = <String>{};
    var id = entry.groupId;
    while (id != null && seen.add(id)) {
      final group = groups[id];
      if (group == null) break;
      parts.insert(0, group.name);
      if (!full) break;
      id = group.parentId;
    }
    return parts.join(' / ');
  }

  String _columnValue(VaultEntry entry, EntryColumn column) => switch (column) {
    EntryColumn.otp => entry.hasOtp ? '1' : '0',
    EntryColumn.mcp => entry.mcp.allowed ? '1' : '0',
    EntryColumn.title => entry.title,
    EntryColumn.username => entry.username,
    // The table never discloses passwords, even when this column is enabled.
    EntryColumn.password => entry.password.isEmpty ? '' : '••••••••',
    EntryColumn.url => entry.url,
    EntryColumn.notes => entry.notes.replaceAll('\n', ' '),
    EntryColumn.group => _groupPath(entry),
    EntryColumn.groupPath => _groupPath(entry, full: true),
    EntryColumn.hasAttachments => entry.hasAttachments ? '1' : '0',
    EntryColumn.attachments => entry.attachmentNames.join(', '),
    EntryColumn.created => _formatDate(entry.createdAt),
    EntryColumn.modified => _formatDate(entry.modifiedAt),
    EntryColumn.expires =>
      entry.expires ? _formatDate(entry.expiresAt) : 'Never',
    EntryColumn.size => _formatSize(entry.sizeBytes),
    EntryColumn.backgroundColor => entry.backgroundColor ?? '',
    EntryColumn.passwordStrength =>
      _strengths[entry.id]?.$2['quality']?.toString() ?? '',
  };

  void _setColumns(EntryColumnLayout layout) {
    if (!layout.visible.contains(_sort)) {
      _sort = layout.order.firstWhere(layout.visible.contains);
      _ascending = true;
    }
    unawaited(
      c.setEntryColumnLayout(layout).catchError((Object _) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Column layout changed, but could not be saved.'),
            ),
          );
        }
      }),
    );
  }

  void _fitColumns() => _setColumns(c.entryColumnLayout.copyWith(widths: {}));

  void _resetColumns() {
    _sort = EntryColumn.title;
    _ascending = true;
    _setColumns(EntryColumnLayout.defaults());
  }

  Future<void> _configureColumns() async {
    final layout = await showDialog<EntryColumnLayout>(
      context: context,
      builder: (_) => Theme(
        data: ThemeData.dark(useMaterial3: false).copyWith(
          visualDensity: VisualDensity.compact,
          colorScheme: const ColorScheme.dark(
            primary: Color(0xff72b7ae),
            surface: panel,
          ),
        ),
        child: EntryColumnChooser(layout: c.entryColumnLayout),
      ),
    );
    if (mounted && layout != null) _setColumns(layout);
  }

  Future<void> _columnMenu(BuildContext context, Offset point) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final localPoint = overlay.globalToLocal(point);
    final layout = c.entryColumnLayout;
    final menuText = TextStyle(
      fontSize: 12,
      fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
    );
    final action = await showMenu<Object>(
      context: context,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(2),
        side: const BorderSide(color: border),
      ),
      position: RelativeRect.fromRect(
        Rect.fromPoints(localPoint, localPoint),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final column in layout.order)
          PopupMenuItem<Object>(
            key: ValueKey('column-menu-${column.name}'),
            value: column,
            enabled:
                !layout.visible.contains(column) || layout.visible.length > 1,
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Semantics(
              checked: layout.visible.contains(column),
              child: Row(
                children: [
                  SizedBox(
                    width: 24,
                    child: layout.visible.contains(column)
                        ? const Icon(Icons.check, size: 16)
                        : null,
                  ),
                  Text(column.label, style: menuText),
                ],
              ),
            ),
          ),
        const PopupMenuDivider(),
        for (final action in const [
          ('configure', 'Columns…'),
          ('fit', 'Fit to window'),
          ('contents', 'Fit to contents'),
          ('reset', 'Reset to defaults'),
        ])
          PopupMenuItem(
            value: action.$1,
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Text(action.$2, style: menuText),
          ),
      ],
    );
    if (!mounted) return;
    if (action is EntryColumn) {
      final visible = {...c.entryColumnLayout.visible};
      if (!visible.remove(action)) visible.add(action);
      if (visible.isNotEmpty) {
        _setColumns(c.entryColumnLayout.copyWith(visible: visible));
      }
    } else if (action == 'configure') {
      await _configureColumns();
    } else if (action == 'fit') {
      _fitColumns();
    } else if (action == 'contents') {
      _fitContents();
    } else if (action == 'reset') {
      _resetColumns();
    }
  }

  Map<EntryColumn, double> _columnWidths(double available) {
    final columns = _visibleColumns;
    final overrides = _resizingWidths ?? c.entryColumnLayout.widths;
    final widths = <EntryColumn, double>{
      for (final col in columns)
        col: col.iconOnly ? 40 : (overrides[col] ?? col.defaultWidth),
    };
    if (overrides.isEmpty) {
      final fixed = columns.where((col) => col.iconOnly).length * 40;
      final flexible = columns.where((col) => !col.iconOnly).toList();
      final total = flexible.fold<double>(0, (sum, col) => sum + widths[col]!);
      for (final col in flexible) {
        widths[col] = math.max(80, (available - fixed) * widths[col]! / total);
      }
    }
    return widths;
  }

  void _moveColumn(EntryColumn source, EntryColumn target, bool after) {
    if (source == target) return;
    final order = [...c.entryColumnLayout.order]..remove(source);
    order.insert(order.indexOf(target) + (after ? 1 : 0), source);
    _setColumns(c.entryColumnLayout.copyWith(order: order));
  }

  Widget _columnHeader(
    BuildContext context,
    EntryColumn column,
    double width,
    Map<EntryColumn, double> widths,
  ) {
    Widget label() => column.iconOnly
        ? Icon(switch (column) {
            EntryColumn.hasAttachments => Icons.attach_file,
            EntryColumn.mcp => Icons.hub_outlined,
            EntryColumn.passwordStrength => Icons.lock_outline,
            EntryColumn.backgroundColor => Icons.palette_outlined,
            _ => Icons.access_time,
          }, size: 15)
        : Text(
            column.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
          );
    return SizedBox(
      key: ValueKey('entry-header-${column.name}'),
      width: width,
      child: Row(
        children: [
          Expanded(
            child: Builder(
              builder: (targetContext) {
                bool isAfter(Offset point) {
                  final box = targetContext.findRenderObject()! as RenderBox;
                  return box.globalToLocal(point).dx > box.size.width / 2;
                }

                return DragTarget<EntryColumn>(
                  onWillAcceptWithDetails: (details) => details.data != column,
                  onMove: (details) {
                    final drop = (column, isAfter(details.offset));
                    if (_columnDrop != drop) setState(() => _columnDrop = drop);
                  },
                  onLeave: (_) {
                    if (_columnDrop?.$1 == column) {
                      setState(() => _columnDrop = null);
                    }
                  },
                  onAcceptWithDetails: (details) {
                    _moveColumn(details.data, column, isAfter(details.offset));
                    setState(() => _columnDrop = null);
                  },
                  builder: (context, candidates, rejected) => Container(
                    decoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(
                          color: _columnDrop == (column, false)
                              ? const Color(0xff72b7ae)
                              : Colors.transparent,
                          width: 2,
                        ),
                        right: BorderSide(
                          color: _columnDrop == (column, true)
                              ? const Color(0xff72b7ae)
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                    child: Draggable<EntryColumn>(
                      data: column,
                      axis: Axis.horizontal,
                      dragAnchorStrategy: pointerDragAnchorStrategy,
                      allowedButtonsFilter: (buttons) =>
                          buttons == kPrimaryButton,
                      onDragEnd: (_) {
                        if (mounted) setState(() => _columnDrop = null);
                      },
                      feedback: Material(
                        color: selection,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text(
                            column.label,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                      child: Tooltip(
                        message:
                            '${column.label} · Drag to reorder; right-click for columns',
                        child: InkWell(
                          onTap: () => setState(() {
                            if (_sort == column) {
                              _ascending = !_ascending;
                            } else {
                              _sort = column;
                              _ascending = true;
                            }
                          }),
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: column.iconOnly ? 0 : 4,
                            ),
                            child: Row(
                              children: [
                                Expanded(child: label()),
                                if (_sort == column)
                                  Icon(
                                    _ascending
                                        ? Icons.arrow_drop_up
                                        : Icons.arrow_drop_down,
                                    size: column.iconOnly ? 12 : 16,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (!column.iconOnly)
            MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              child: GestureDetector(
                key: ValueKey('entry-resize-${column.name}'),
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (_) => setState(() {
                  _resizingWidths = {...c.entryColumnLayout.widths, ...widths};
                }),
                onHorizontalDragUpdate: (details) => setState(() {
                  final current = _resizingWidths![column]!;
                  _resizingWidths![column] = (current + details.delta.dx)
                      .clamp(80, 1200)
                      .toDouble();
                }),
                onHorizontalDragEnd: (_) {
                  final updated = _resizingWidths;
                  setState(() => _resizingWidths = null);
                  if (updated != null) {
                    _setColumns(c.entryColumnLayout.copyWith(widths: updated));
                  }
                },
                onHorizontalDragCancel: () =>
                    setState(() => _resizingWidths = null),
                child: const SizedBox(
                  width: 6,
                  height: 28,
                  child: Center(
                    child: SizedBox(
                      width: 1,
                      height: 16,
                      child: ColoredBox(color: border),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _mcpIcon(McpAccess access, String key) {
    final label = access.allowed && access.mode == 'type'
        ? 'MCP · Auto-Type only'
        : access.allowed
        ? (access.mode == 'allow'
              ? 'Shared with MCP'
              : 'Shared with MCP via folder')
        : (access.mode == 'deny' ? 'Excluded from MCP' : 'Not shared with MCP');
    return Tooltip(
      message: label,
      child: Icon(
        access.allowed
            ? (access.mode == 'type'
                  ? Icons.keyboard_outlined
                  : Icons.hub_outlined)
            : Icons.remove_rounded,
        key: ValueKey(key),
        semanticLabel: label,
        size: 15,
        color: access.allowed
            ? const Color(0xff84d9c9)
            : const Color(0xff80888b),
      ),
    );
  }

  Widget _entryCell(VaultEntry entry, EntryColumn column) {
    if (column == EntryColumn.mcp) {
      return _mcpIcon(entry.mcp, 'entry-mcp-${entry.id}');
    }
    if (column == EntryColumn.hasAttachments) {
      return entry.hasAttachments
          ? Tooltip(
              message:
                  '${entry.attachmentCount} attachment${entry.attachmentCount == 1 ? '' : 's'}',
              child: Icon(
                Icons.attach_file,
                key: ValueKey('entry-attachments-${entry.id}'),
                size: 16,
                color: muted,
                semanticLabel: 'Has attachments',
              ),
            )
          : const SizedBox.shrink();
    }
    if (column == EntryColumn.passwordStrength) return _strengthCell(entry);
    if (column == EntryColumn.backgroundColor) {
      final value = entry.backgroundColor;
      if (value == null) return const SizedBox.shrink();
      return Tooltip(
        message: 'Background color: $value',
        child: Center(
          child: Container(
            key: ValueKey('entry-color-${entry.id}'),
            width: 14,
            height: 18,
            decoration: BoxDecoration(
              color: Color(
                0xff000000 | int.parse(value.substring(1), radix: 16),
              ),
              border: Border.all(color: muted),
            ),
          ),
        ),
      );
    }
    if (column == EntryColumn.otp) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: () {
          if (!c.readsBlocked) {
            _selectEntry(entry);
            widget.onCopyOtp?.call(entry);
          }
        },
        child: SizedBox(
          height: 30,
          child: entry.hasOtp
              ? Tooltip(
                  message: entry.otpValid
                      ? 'TOTP configured · Double-click to copy'
                      : 'Invalid TOTP settings · Double-click to set up',
                  child: Icon(
                    entry.otpValid
                        ? Icons.access_time
                        : Icons.timer_off_outlined,
                    key: ValueKey('entry-otp-${entry.id}'),
                    size: 16,
                    color: entry.otpValid ? muted : Colors.orangeAccent,
                    semanticLabel: entry.otpValid
                        ? 'TOTP configured'
                        : 'Invalid TOTP settings',
                  ),
                )
              : null,
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: column == EntryColumn.title
          ? Row(
              children: [
                VaultIcon(
                  iconId: entry.iconId,
                  customIcon: entry.customIcon,
                  size: 16,
                  color: muted,
                ),
                const SizedBox(width: 7),
                Expanded(child: cell(entry.title)),
              ],
            )
          : column == EntryColumn.password
          ? Text(
              _columnValue(entry, column),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: passwordTextStyle.copyWith(fontSize: 13),
            )
          : cell(_columnValue(entry, column)),
    );
  }

  Widget table() {
    final rows = entries;
    final selectedRows = rows
        .where((e) => _entrySelection.contains(e.id))
        .toList();
    return ColoredBox(
      key: const ValueKey('desktop-entry-table'),
      color: bg,
      child: Focus(
        focusNode: _tableFocus,
        autofocus: true,
        onKeyEvent: tableKey,
        child: LayoutBuilder(
          builder: (context, box) {
            final widths = _columnWidths(math.max(680.0, box.maxWidth));
            final columns = _visibleColumns;
            final width = math.max(
              box.maxWidth,
              widths.values.fold<double>(0, (sum, width) => sum + width),
            );
            return Scrollbar(
              controller: _horizontal,
              thumbVisibility: true,
              notificationPredicate: (n) => n.metrics.axis == Axis.horizontal,
              child: SingleChildScrollView(
                controller: _horizontal,
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: width,
                  height: box.maxHeight,
                  child: Column(
                    children: [
                      GestureDetector(
                        key: const ValueKey('entry-column-header'),
                        behavior: HitTestBehavior.opaque,
                        onSecondaryTapDown: (details) =>
                            _columnMenu(context, details.globalPosition),
                        child: Container(
                          height: 28,
                          color: const Color(0xff303335),
                          child: Row(
                            children: [
                              for (final column in columns)
                                _columnHeader(
                                  context,
                                  column,
                                  widths[column]!,
                                  widths,
                                ),
                            ],
                          ),
                        ),
                      ),
                      Expanded(
                        child: Scrollbar(
                          controller: _vertical,
                          thumbVisibility: true,
                          child: rows.isEmpty
                              ? ListView(
                                  controller: _vertical,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.all(16),
                                      child: Text(
                                        c.query.isEmpty
                                            ? 'No entries in this group.'
                                            : 'No entries match your search.',
                                        style: const TextStyle(
                                          color: muted,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              : ListView.builder(
                                  controller: _vertical,
                                  itemExtent: 30,
                                  itemCount: rows.length,
                                  itemBuilder: (context, index) {
                                    final e = rows[index];
                                    return _entryDraggable(
                                      e,
                                      selectedRows,
                                      Semantics(
                                        selected: _entrySelection.contains(
                                          e.id,
                                        ),
                                        onTap: () => _selectEntry(e),
                                        child: GestureDetector(
                                          key: ValueKey('entry-${e.id}'),
                                          onSecondaryTapDown: (d) {
                                            _tableFocus.requestFocus();
                                            if (!_entrySelection.contains(
                                              e.id,
                                            )) {
                                              _selectEntry(e);
                                            } else {
                                              _setCurrent(e.id);
                                            }
                                            entryMenu(e, d.globalPosition);
                                          },
                                          child: Listener(
                                            onPointerDown: (event) =>
                                                _entryPointerDown(e, event),
                                            onPointerUp: (_) =>
                                                _entryPointerUp(e),
                                            onPointerCancel: (_) =>
                                                _collapseOnClick = null,
                                            child: Material(
                                              color:
                                                  _entrySelection.contains(e.id)
                                                  ? selection
                                                  : index.isEven
                                                  ? bg
                                                  : const Color(0xff232527),
                                              child: InkWell(
                                                excludeFromSemantics: true,
                                                onTap: () {},
                                                onDoubleTap: () {
                                                  if (!c.busy) {
                                                    _selectEntry(e);
                                                    widget.onEdit(e);
                                                  }
                                                },
                                                child: Row(
                                                  children: [
                                                    for (final column
                                                        in columns)
                                                      SizedBox(
                                                        key: ValueKey(
                                                          'entry-cell-${e.id}-${column.name}',
                                                        ),
                                                        width: widths[column],
                                                        child: _entryCell(
                                                          e,
                                                          column,
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _copySelectedOtp() {
    final entry = _singleEntry;
    if (entry != null && !c.readsBlocked) widget.onCopyOtp?.call(entry);
  }

  void _showSelectedOtp() {
    final entry = _singleEntry;
    if (entry != null && entry.otpValid && !c.readsBlocked) {
      widget.onShowOtp?.call(entry);
    }
  }

  List<_Action> _otpActions(VaultEntry? entry) => [
    if (widget.onSetupOtp != null)
      _Action(
        'Set up TOTP…',
        entry == null ? null : () => widget.onSetupOtp!(entry),
      ),
    if (widget.onCopyOtp != null)
      _Action(
        'Copy TOTP  Ctrl+T',
        entry == null ? null : () => widget.onCopyOtp!(entry),
      ),
    if (widget.onShowOtp != null)
      _Action(
        'Show TOTP…  Ctrl+Shift+T',
        entry?.otpValid != true ? null : () => widget.onShowOtp!(entry!),
      ),
    if (widget.onRemoveOtp != null && entry?.hasOtp == true)
      _Action('Remove TOTP…', () => widget.onRemoveOtp!(entry!)),
  ];

  Future<void> entryMenu(VaultEntry e, Offset point) async {
    if (c.readsBlocked || _entrySelection.length != 1) return;
    final snapshot = c.vault;
    final readOnly = c.busy;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final localPoint = overlay.globalToLocal(point);
    final actions = [
      if (!readOnly) _Action('Edit entry', () => widget.onEdit(e)),
      _Action('Copy username', () => widget.onCopy(e.username)),
      _Action('Copy password', () => widget.onCopy(e.password)),
      _Action('Copy URL', () => widget.onCopy(e.url)),
      if (!readOnly) ..._otpActions(e),
      if (!readOnly) _Action('Delete entry', () => widget.onDelete(e)),
    ];
    final result = await showMenu<_Action>(
      context: context,
      color: const Color(0xff303335),
      position: RelativeRect.fromRect(
        Rect.fromLTWH(localPoint.dx, localPoint.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final a in actions)
          PopupMenuItem(
            value: a,
            enabled: a.run != null,
            height: 30,
            child: Text(
              a.label,
              style: const TextStyle(color: Color(0xffe1e3e4), fontSize: 12),
            ),
          ),
      ],
    );
    if (mounted &&
        identical(snapshot, c.vault) &&
        (readOnly ? !c.readsBlocked : !c.busy)) {
      result?.run?.call();
    }
  }

  Future<void> groupMenu(VaultGroup group, Offset point) async {
    if (c.busy) return;
    selectGroup(group.id);
    final snapshot = c.vault;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final localPoint = overlay.globalToLocal(point);
    final action = await showMenu<String>(
      context: context,
      color: const Color(0xff303335),
      position: RelativeRect.fromRect(
        Rect.fromLTWH(localPoint.dx, localPoint.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: [
        if (hasChildren(group.id)) ...[
          const PopupMenuItem(
            value: 'sort-ascending',
            height: 30,
            child: Text(
              'Sort A–Z',
              style: TextStyle(color: Color(0xffe1e3e4), fontSize: 12),
            ),
          ),
          const PopupMenuItem(
            value: 'sort-descending',
            height: 30,
            child: Text(
              'Sort Z–A',
              style: TextStyle(color: Color(0xffe1e3e4), fontSize: 12),
            ),
          ),
        ],
        if (McpService.supported) ...[
          PopupMenuItem(
            key: ValueKey('mcp-toggle-${group.id}'),
            value: group.mcp.allowed ? 'mcp-deny' : 'mcp-allow',
            enabled: !group.mcp.blocked,
            height: 30,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.hub_outlined,
                  size: 15,
                  color: group.mcp.allowed ? const Color(0xff84d9c9) : muted,
                ),
                const SizedBox(width: 7),
                Text(
                  group.mcp.blocked
                      ? 'MCP unavailable'
                      : group.mcp.allowed
                      ? 'Exclude from MCP'
                      : 'Share with MCP…',
                  style: const TextStyle(
                    color: Color(0xffe1e3e4),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          if (!group.mcp.blocked && group.mcp.mode != 'inherit')
            PopupMenuItem(
              value: 'mcp-inherit',
              height: 30,
              child: Text(
                group.parentId == null
                    ? 'Reset MCP rule'
                    : 'Use parent MCP rule',
                style: const TextStyle(color: Color(0xffe1e3e4), fontSize: 12),
              ),
            ),
          const PopupMenuDivider(),
        ],
        const PopupMenuItem(
          value: 'rename',
          height: 30,
          child: Text(
            'Rename group…',
            style: TextStyle(color: Color(0xffe1e3e4), fontSize: 12),
          ),
        ),
        const PopupMenuItem(
          value: 'delete',
          height: 30,
          child: Text(
            'Delete group…',
            style: TextStyle(color: Color(0xffe1e3e4), fontSize: 12),
          ),
        ),
      ],
    );
    if (mounted &&
        snapshot != null &&
        identical(snapshot, c.vault) &&
        !c.busy &&
        action != null) {
      selectGroup(group.id);
      if (action.startsWith('sort-')) {
        await sortGroup(group.id, action == 'sort-descending');
      } else {
        widget.onManageGroup(action);
      }
    }
  }

  Widget properties() {
    final session = c.sessionRevision;
    final e = _singleEntry;
    VaultGroup? group;
    for (final g in c.vault!.groups) {
      if (g.id == c.groupId) group = g;
    }
    final multiple = _entrySelection.length > 1;
    final title = multiple
        ? '${_entrySelection.length} entries selected'
        : e?.title ?? group?.name ?? c.vault!.name;
    return ColoredBox(
      key: const ValueKey('desktop-properties'),
      color: panel,
      child: Column(
        children: [
          Container(
            height: 31,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: border)),
            ),
            child: Row(
              children: [
                VaultIcon(
                  iconId: e?.iconId ?? group?.iconId,
                  customIcon: e?.customIcon ?? group?.customIcon,
                  group: e == null,
                  size: 18,
                  color: muted,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (e != null) ...[
                  button(
                    Icons.edit_outlined,
                    'Edit entry',
                    () => widget.onEdit(e),
                  ),
                  button(
                    Icons.delete_outline,
                    'Delete entry',
                    () => widget.onDelete(e),
                  ),
                ] else if (group != null && !multiple)
                  button(
                    Icons.folder_open_outlined,
                    'Manage group',
                    () => widget.onManageGroup('rename'),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Scrollbar(
              controller: _propertiesScroll,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: _propertiesScroll,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: multiple
                      ? [
                          property(
                            'Selection',
                            '${_entrySelection.length} entries',
                          ),
                        ]
                      : e == null
                      ? [
                          property('Group', title),
                          property('Path', groupPath(group?.id)),
                          property(
                            'Entries',
                            '${c.vault!.entryCount(group?.id)}',
                          ),
                        ]
                      : [
                          property(
                            'Username',
                            e.username,
                            copy: () => widget.onCopy(e.username),
                          ),
                          property(
                            'Password',
                            _reveal ? e.password : '••••••••',
                            valueStyle: passwordTextStyle.copyWith(
                              fontSize: 13,
                            ),
                            copy: () => widget.onCopy(e.password),
                            extra: button(
                              _reveal
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              _reveal ? 'Hide password' : 'Show password',
                              () => setState(() => _reveal = !_reveal),
                              readOnly: true,
                            ),
                          ),
                          if (e.hasOtp)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 400,
                                  ),
                                  child: OtpCodeView(
                                    identity: (session, e.id, e.data['otp']),
                                    fetchCode: () => c.otpCode(e.id, session),
                                    onCopy: (_) async =>
                                        widget.onCopyOtp?.call(e),
                                  ),
                                ),
                              ),
                            ),
                          property(
                            'URL',
                            e.url,
                            copy: () => widget.onCopy(e.url),
                          ),
                          property('Group', groupPath(e.groupId)),
                          property(
                            'Notes',
                            e.notes,
                            copy: e.notes.isEmpty
                                ? null
                                : () => widget.onCopy(e.notes),
                          ),
                        ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String groupPath(String? id) {
    final groups = {for (final g in c.vault!.groups) g.id: g},
        path = <String>[],
        visited = <String>{};
    while (id != null && visited.add(id)) {
      final g = groups[id];
      if (g == null) break;
      path.insert(0, g.name);
      id = g.parentId;
    }
    return path.isEmpty ? c.vault!.name : path.join(' / ');
  }

  Widget property(
    String label,
    String value, {
    VoidCallback? copy,
    Widget? extra,
    TextStyle? valueStyle,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 1),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 82,
          child: Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              label,
              style: const TextStyle(fontSize: 11, color: muted),
            ),
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: SelectableText(
              value.isEmpty ? '—' : value,
              style: valueStyle ?? const TextStyle(fontSize: 12),
            ),
          ),
        ),
        if (extra != null) extra,
        if (copy != null)
          button(
            Icons.content_copy_outlined,
            'Copy ${label.toLowerCase()}',
            copy,
            readOnly: true,
          ),
      ],
    ),
  );
  Widget status() => Container(
    height: 22,
    decoration: const BoxDecoration(
      color: Color(0xff2c2e30),
      border: Border(top: BorderSide(color: border)),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Row(
      children: [
        Icon(
          c.hasSftpConnection ? Icons.sync_rounded : Icons.lock_open_outlined,
          size: 13,
          color: muted,
        ),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            c.hasSftpConnection ? c.syncState : 'Local vault',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, color: muted),
          ),
        ),
        Text(
          '${c.filteredEntries.length} entries',
          style: const TextStyle(fontSize: 11, color: muted),
        ),
      ],
    ),
  );
}

class _Action {
  const _Action(this.label, this.run);
  final String label;
  final VoidCallback? run;
}

class _TreeRow {
  const _TreeRow(this.group, this.depth, this.children);
  final VaultGroup group;
  final int depth;
  final bool children;
}

sealed class _VaultDrag {
  const _VaultDrag(this.path, this.owner);
  final String path;
  final Object owner;
}

class _GroupDrag extends _VaultDrag {
  const _GroupDrag(this.id, super.path, super.owner);
  final String id;
}

class _EntryDrag extends _VaultDrag {
  const _EntryDrag(this.ids, super.path, super.owner);
  final List<String> ids;
}

class _GroupDrop {
  const _GroupDrop(
    this.target,
    this.parent,
    this.index,
    this.zone, {
    this.entry = false,
  });
  final bool entry;
  final String target, parent;
  final int? index;
  final int zone;
  @override
  bool operator ==(Object other) =>
      other is _GroupDrop &&
      target == other.target &&
      parent == other.parent &&
      index == other.index &&
      zone == other.zone &&
      entry == other.entry;
  @override
  int get hashCode => Object.hash(target, parent, index, zone, entry);
}
