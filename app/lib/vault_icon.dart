import 'dart:typed_data';
import 'package:flutter/material.dart';

/// Displays only artwork saved in the vault; never requests remote favicons.
class VaultIcon extends StatelessWidget {
  const VaultIcon({
    super.key,
    this.iconId,
    this.customIcon,
    this.group = false,
    this.size = 24,
    this.color,
  });
  final int? iconId;
  final Uint8List? customIcon;
  final bool group;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final fallback = Icon(
      keepassIcon(iconId, group: group),
      size: size,
      color: color,
    );
    final bytes = customIcon;
    if (bytes == null) return fallback;
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(
      1,
      256,
    );
    return Image(
      image: ResizeImage(
        MemoryImage(bytes),
        width: pixels,
        height: pixels,
        policy: ResizeImagePolicy.fit,
      ),
      width: size,
      height: size,
      fit: BoxFit.contain,
      excludeFromSemantics: true,
      errorBuilder: (_, error, stack) => fallback,
    );
  }
}

// IDs follow KeePassLib/PwEnums.cs (PwIcon). Material symbols preserve the
// selected icon's meaning; custom thumbnails retain their original artwork.
// https://github.com/dlech/KeePass2.x/blob/master/KeePassLib/PwEnums.cs
IconData keepassIcon(int? id, {bool group = false}) => switch (id) {
  0 => Icons.key_rounded,
  1 => Icons.public,
  2 => Icons.warning_amber_rounded,
  3 => Icons.dns_outlined,
  4 => Icons.folder_special_outlined,
  5 => Icons.chat_outlined,
  6 => Icons.extension_outlined,
  7 => Icons.description_outlined,
  8 => Icons.lan_outlined,
  9 => Icons.badge_outlined,
  10 => Icons.task_outlined,
  11 => Icons.camera_alt_outlined,
  12 => Icons.wifi,
  13 => Icons.vpn_key_outlined,
  14 => Icons.bolt,
  15 => Icons.scanner_outlined,
  16 => Icons.travel_explore,
  17 => Icons.album_outlined,
  18 => Icons.monitor,
  19 => Icons.email_outlined,
  20 => Icons.settings_outlined,
  21 => Icons.assignment_turned_in_outlined,
  22 => Icons.note_add_outlined,
  23 => Icons.desktop_windows_outlined,
  24 => Icons.battery_alert_outlined,
  25 => Icons.markunread_mailbox_outlined,
  26 => Icons.save_outlined,
  27 => Icons.storage,
  28 => Icons.help_outline,
  29 => Icons.enhanced_encryption_outlined,
  30 => Icons.terminal,
  31 => Icons.print_outlined,
  32 => Icons.apps,
  33 => Icons.play_arrow_rounded,
  34 => Icons.tune,
  35 => Icons.language,
  36 => Icons.archive_outlined,
  37 => Icons.account_balance_outlined,
  38 => Icons.window_outlined,
  39 => Icons.schedule,
  40 => Icons.mark_email_read_outlined,
  41 => Icons.flag_outlined,
  42 => Icons.memory,
  43 => Icons.delete_outline,
  44 => Icons.sticky_note_2_outlined,
  45 => Icons.timer_off_outlined,
  46 => Icons.info_outline,
  47 => Icons.inventory_2_outlined,
  48 => Icons.folder_outlined,
  49 => Icons.folder_open_outlined,
  50 => Icons.folder_zip_outlined,
  51 => Icons.lock_open_outlined,
  52 => Icons.lock_outline,
  53 => Icons.check_circle_outline,
  54 => Icons.edit_outlined,
  55 => Icons.image_outlined,
  56 => Icons.menu_book,
  57 => Icons.list_alt,
  58 => Icons.manage_accounts_outlined,
  59 => Icons.build_outlined,
  60 => Icons.home_outlined,
  61 => Icons.star_outline,
  62 => Icons.computer,
  63 => Icons.draw_outlined,
  64 => Icons.apple,
  65 => Icons.article_outlined,
  66 => Icons.payments_outlined,
  67 => Icons.workspace_premium_outlined,
  68 => Icons.smartphone,
  _ => group ? Icons.folder_outlined : Icons.key_rounded,
};
