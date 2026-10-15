import 'package:flutter/material.dart';
import 'entry_columns.dart';

class EntryColumnChooser extends StatefulWidget {
  const EntryColumnChooser({super.key, required this.layout});
  final EntryColumnLayout layout;

  @override
  State<EntryColumnChooser> createState() => _EntryColumnChooserState();
}

class _EntryColumnChooserState extends State<EntryColumnChooser> {
  late EntryColumnLayout layout = widget.layout;

  void move(int from, int to) {
    final order = [...layout.order];
    final column = order.removeAt(from);
    order.insert(to, column);
    setState(() => layout = layout.copyWith(order: order));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    elevation: 0,
    backgroundColor: const Color(0xff2c2e30),
    title: const Text('Columns'),
    content: SizedBox(
      width: 440,
      height: 360,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Choose columns and drag to change their order.'),
          const SizedBox(height: 12),
          Expanded(
            child: ReorderableListView.builder(
              buildDefaultDragHandles: false,
              itemCount: layout.order.length,
              onReorder: (from, to) => move(from, to > from ? to - 1 : to),
              itemBuilder: (context, index) {
                final column = layout.order[index];
                final checked = layout.visible.contains(column);
                return SizedBox(
                  key: ValueKey('column-option-${column.name}'),
                  height: 32,
                  child: Row(
                    children: [
                      ReorderableDragStartListener(
                        index: index,
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(Icons.drag_indicator, size: 16),
                        ),
                      ),
                      Expanded(
                        child: CheckboxListTile(
                          key: ValueKey('column-check-${column.name}'),
                          dense: true,
                          visualDensity: const VisualDensity(
                            horizontal: -4,
                            vertical: -4,
                          ),
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(
                            column.label,
                            style: const TextStyle(fontSize: 12),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          value: checked,
                          onChanged: checked && layout.visible.length == 1
                              ? null
                              : (value) => setState(() {
                                  final visible = {...layout.visible};
                                  if (value == true) {
                                    visible.add(column);
                                  } else {
                                    visible.remove(column);
                                  }
                                  layout = layout.copyWith(visible: visible);
                                }),
                        ),
                      ),
                      IconButton(
                        key: ValueKey('column-up-${column.name}'),
                        tooltip: 'Move ${column.label} up',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 28,
                        ),
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.arrow_upward, size: 16),
                        onPressed: index == 0
                            ? null
                            : () => move(index, index - 1),
                      ),
                      IconButton(
                        key: ValueKey('column-down-${column.name}'),
                        tooltip: 'Move ${column.label} down',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 28,
                        ),
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.arrow_downward, size: 16),
                        onPressed: index == layout.order.length - 1
                            ? null
                            : () => move(index, index + 1),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => setState(() => layout = EntryColumnLayout.defaults()),
        child: const Text('Reset to defaults'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, layout),
        child: const Text('Apply'),
      ),
    ],
  );
}
