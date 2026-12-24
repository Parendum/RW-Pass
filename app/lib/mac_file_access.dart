import 'dart:io';
import 'package:flutter/services.dart';

/// The Mac App Store build needs folder access for atomic vault saves.
/// Direct downloads and other platforms keep their existing file handling.
class MacFileAccess {
  static const _channel = MethodChannel('rw_pass/desktop');
  static bool sandboxed = false;

  static Future<void> initialize() async {
    if (Platform.isMacOS) {
      sandboxed = await _channel.invokeMethod<bool>('isSandboxed') ?? false;
    }
  }

  static Future<bool> authorize(String path, {bool folder = false}) async {
    if (!sandboxed) return true;
    return await _channel.invokeMethod<bool>('authorizeFile', {
          'path': path,
          'folder': folder,
        }) ??
        false;
  }
}
