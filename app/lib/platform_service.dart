import 'package:flutter/services.dart';

class PlatformService {
  static const channel = MethodChannel('wang.ruiz.rw_pass/platform');
  Future<T?> invoke<T>(String method, [Map<String, dynamic>? arguments]) async {
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    }
  }

  Future<Map<String, dynamic>> status(String method) async {
    final result = await invoke<Map>(method);
    return result == null
        ? {'available': false}
        : Map<String, dynamic>.from(result);
  }
}
