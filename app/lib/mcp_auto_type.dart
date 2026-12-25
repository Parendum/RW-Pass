import 'dart:io';
import 'package:flutter/services.dart';
import 'mac_file_access.dart';

/// No RPC result or platform exception from this channel is forwarded to MCP.
class McpAutoType {
  McpAutoType({this.channel = const MethodChannel('rw_pass/desktop')});
  final MethodChannel channel;
  static bool get supported => Platform.isMacOS && !MacFileAccess.sandboxed;

  Future<bool> _invoke(String method, [Map<String, dynamic>? args]) async {
    try {
      return await channel.invokeMethod<bool>(method, args) == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> permission({bool prompt = false}) =>
      _invoke('autoTypePermission', {'prompt': prompt});

  Future<bool> send(Map<String, dynamic> plan, bool Function() current) async {
    final steps = plan['steps'] as List;
    if (steps.isEmpty || !current()) return false;
    bool fresh(Map step) =>
        step['expires'] == null ||
        DateTime.now().millisecondsSinceEpoch + 1000 <
            (step['expires'] as int) * 1000;
    try {
      if (!await _invoke('autoTypeBegin', {'origin': plan['origin']})) {
        return false;
      }
      for (final step in steps.cast<Map>()) {
        if (!current() || !fresh(step)) return false;
        final kind = step['kind'] as String;
        if (kind == 'TAB') {
          if (!await _invoke('autoTypeSend', {'kind': 'TAB'})) return false;
          // Allow the browser to move focus before checking the next target.
          await Future<void>.delayed(const Duration(milliseconds: 150));
          continue;
        }
        if (!const {'USERNAME', 'PASSWORD', 'TOTP'}.contains(kind)) {
          return false;
        }
        final text = step['value'] as String;
        if (text.isEmpty || text.length > 512) return false;
        for (final scalar in text.runes) {
          if (!current() || !fresh(step)) return false;
          final sent = await _invoke('autoTypeSend', {
            'kind': kind,
            'value': String.fromCharCode(scalar),
          });
          if (!sent) return false;
        }
      }
      return current();
    } finally {
      await _invoke('autoTypeEnd');
    }
  }
}

const autoTypePatterns = <String, String>{
  '': 'Default · Username → Tab → Password',
  '{USERNAME}{TAB}{PASSWORD}': 'Username → Tab → Password',
  '{USERNAME}{TAB}{TAB}{PASSWORD}': 'Username → Tab × 2 → Password',
  '{USERNAME}{TAB}{PASSWORD}{TAB}{TOTP}':
      'Username → Tab → Password → Tab → TOTP',
  '{PASSWORD}{TAB}{TOTP}': 'Password → Tab → TOTP',
  '{USERNAME}': 'Username only',
  '{PASSWORD}': 'Password only',
  '{TOTP}': 'TOTP only',
  'off': 'Disable Auto-Type',
};

bool validAutoTypeSequence(String value) {
  if (value.isEmpty || value.length > 96) return false;
  final parts = value.split(RegExp(r'(?:\{TAB\}){1,3}'));
  return parts.toSet().length == parts.length &&
      parts.every(const {'{USERNAME}', '{PASSWORD}', '{TOTP}'}.contains);
}
