import 'package:flutter/material.dart';

class EntryCountBadge extends StatelessWidget {
  const EntryCountBadge(this.count, {super.key, required this.selected});

  final int count;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final (background, foreground) = switch ((dark, selected)) {
      (true, true) => (const Color(0xff244143), const Color(0xffaff0e5)),
      (true, false) => (const Color(0xff34383a), const Color(0xffc7cdcf)),
      (false, true) => (const Color(0xffc3e1d9), const Color(0xff11574f)),
      (false, false) => (const Color(0xffdfe6e2), const Color(0xff50615e)),
    };
    return Container(
      height: 17,
      constraints: const BoxConstraints(minWidth: 22, maxWidth: 52),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(9),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          '$count',
          semanticsLabel: count == 1 ? '1 entry' : '$count entries',
          style: TextStyle(
            color: foreground,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}
