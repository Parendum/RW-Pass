import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Window visibility and tray actions are implemented by each desktop runner.
/// Vault locking and confirmation before quitting remain in the Flutter UI.
class DesktopWindowService {
  DesktopWindowService({
    this.onLock,
    this.onQuit,
    this.onBackgrounded,
    MethodChannel? channel,
    TargetPlatform? platform,
    this.timeout = const Duration(seconds: 5),
  }) : _channel = channel ?? const MethodChannel('rw_pass/desktop'),
       _platform = platform ?? defaultTargetPlatform {
    if (supported) _channel.setMethodCallHandler(_handle);
  }

  final FutureOr<void> Function()? onLock;
  final FutureOr<void> Function()? onQuit;
  final FutureOr<void> Function()? onBackgrounded;
  final Duration timeout;
  final MethodChannel _channel;
  final TargetPlatform _platform;
  final Map<String, Future<void>> _pendingEvents = {};
  final Map<Completer<bool>, Timer> _pendingCalls = {};
  Future<void> _events = Future<void>.value();
  bool _disposed = false;

  bool get supported =>
      !kIsWeb &&
      switch (_platform) {
        TargetPlatform.linux ||
        TargetPlatform.macOS ||
        TargetPlatform.windows => true,
        _ => false,
      };

  Future<bool> configure({required bool closeToTray}) =>
      _invoke('configure', {'closeToTray': closeToTray});

  Future<bool> configureSafari({required bool enabled}) =>
      _invoke('safari', {'enabled': enabled});

  Future<bool> safariPreferences() => _invoke('safariPreferences');

  Future<bool> show() => _invoke('show');

  Future<bool> quit() => _invoke('quit');

  Future<bool> _invoke(String method, [Map<String, dynamic>? arguments]) {
    if (_disposed || !supported) return Future.value(false);
    final completion = Completer<bool>();
    final pendingCalls = _pendingCalls;
    void finish(bool success) {
      final timer = pendingCalls.remove(completion);
      if (timer == null) return;
      timer.cancel();
      completion.complete(success);
    }

    pendingCalls[completion] = Timer(timeout, () => finish(false));
    try {
      // Observe the native future even after disposal or the deadline. Native
      // work may finish later, but cannot revive a cancelled window operation.
      unawaited(
        _channel
            .invokeMethod<bool>(method, arguments)
            .then<void>(
              (result) => finish(result != false),
              onError: (Object _, StackTrace _) => finish(false),
            ),
      );
    } catch (_) {
      finish(false);
    }
    return completion.future;
  }

  Future<void> _handle(MethodCall call) {
    if (_disposed) return Future<void>.value();
    final callback = switch (call.method) {
      'lock' => onLock,
      'quit' => onQuit,
      'backgrounded' => onBackgrounded,
      _ => throw MissingPluginException('Unknown desktop window action.'),
    };
    final pending = _pendingEvents[call.method];
    if (pending != null) return pending;
    final event = _events.then((_) async {
      if (!_disposed) await callback?.call();
    });
    _pendingEvents[call.method] = event;
    // Serialize native actions and coalesce repeated clicks while a dialog or
    // vault lock is pending. Outbound quit remains independent of this queue.
    _events = event.catchError((Object _) {});
    unawaited(
      event.then<void>(
        (_) => _pendingEvents.remove(call.method),
        onError: (Object _, StackTrace _) {
          _pendingEvents.remove(call.method);
        },
      ),
    );
    return event;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final call in _pendingCalls.entries.toList()) {
      call.value.cancel();
      call.key.complete(false);
    }
    _pendingCalls.clear();
    if (supported) _channel.setMethodCallHandler(null);
  }
}
