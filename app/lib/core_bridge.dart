import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'package:ffi/ffi.dart';

abstract class VaultCore {
  Future<dynamic> call(
    String operation, [
    Map<String, dynamic> args = const {},
  ]);
  void dispose();
}

class CoreException implements Exception {
  const CoreException(this.message, [this.code = 'core_error']);
  final String message;
  final String code;
  @override
  String toString() => message;
}

dynamic decodeCoreResponse(String response) {
  final body = jsonDecode(response) as Map<String, dynamic>;
  if (body['ok'] != true) {
    throw CoreException(
      body['error']?.toString() ?? 'The vault operation failed.',
      body['code']?.toString() ?? 'core_error',
    );
  }
  return body['data'];
}

/// Network calls can wait for an SSH timeout. Keep the vault worker free for
/// browser lookups, local reads and locking, even during a transfer.
class NativeVaultCore implements VaultCore {
  final _vault = _CoreWorker();
  _CoreWorker? _network;

  @override
  Future<dynamic> call(
    String operation, [
    Map<String, dynamic> args = const {},
  ]) {
    if (_vault._closed) {
      return Future.error(const CoreException('Vault service has closed.'));
    }
    final worker = switch (operation) {
      'sync' || 'sftp_download' || 'sftp_probe' => _network ??= _CoreWorker(),
      _ => _vault,
    };
    return worker.call(operation, args);
  }

  @override
  void dispose() {
    _vault.dispose();
    _network?.dispose();
  }
}

class _CoreWorker implements VaultCore {
  final _pending = <int, Completer<dynamic>>{};
  final _ready = Completer<SendPort>();
  final _receive = ReceivePort();
  Isolate? _isolate;
  int _next = 0;
  bool _closed = false;

  _CoreWorker() {
    _receive.listen((dynamic message) {
      if (message is SendPort) {
        _ready.complete(message);
      } else if (message is List) {
        final pending = _pending.remove(message[0]);
        if (message[1] == true) {
          pending?.complete(message[2]);
        } else {
          pending?.completeError(CoreException(message[2], message[3]));
        }
      }
    });
    Isolate.spawn(_worker, _receive.sendPort)
        .then((isolate) {
          _isolate = isolate;
          if (_closed) isolate.kill(priority: Isolate.immediate);
        })
        .catchError((Object error) {
          if (!_ready.isCompleted) _ready.completeError(error);
        });
  }

  @override
  Future<dynamic> call(
    String operation, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (_closed) throw const CoreException('Vault service has closed.');
    final port = await _ready.future;
    if (_closed) throw const CoreException('Vault service has closed.');
    final id = _next++;
    final result = Completer<dynamic>();
    _pending[id] = result;
    port.send([
      id,
      jsonEncode({'op': operation, ...args}),
    ]);
    return result.future;
  }

  @override
  void dispose() {
    _closed = true;
    _isolate?.kill(priority: Isolate.immediate);
    _receive.close();
    for (final pending in _pending.values) {
      pending.completeError(const CoreException('Vault service has closed.'));
    }
    _pending.clear();
  }
}

typedef _CallNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _CallDart = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

DynamicLibrary _openLibrary() {
  if (Platform.isIOS) return DynamicLibrary.process();
  final name = Platform.isWindows
      ? 'rw_pass_core.dll'
      : Platform.isMacOS
      ? 'librw_pass_core.dylib'
      : 'librw_pass_core.so';
  final executable = File(Platform.resolvedExecutable).parent.path;
  final candidates = <String>[
    if (Platform.environment['RW_PASS_CORE_LIBRARY'] case final String override)
      override,
    '$executable/lib/$name',
    '$executable/$name',
    if (Platform.isMacOS) '$executable/../Frameworks/$name',
    '${Directory.current.path}/../core/target/release/$name',
    '${Directory.current.path}/../core/target/debug/$name',
    '${Directory.current.path}/core/target/release/$name',
    name,
  ];
  for (final path in candidates) {
    try {
      return DynamicLibrary.open(path);
    } catch (_) {
      /* Try next location. */
    }
  }
  throw const CoreException(
    'The secure vault engine could not be loaded. '
        'Install the complete RW Pass application or build its Rust core.',
    'engine_unavailable',
  );
}

void _worker(SendPort parent) {
  final receive = ReceivePort();
  _CallDart? call;
  _FreeDart? free;
  Object? startupError;
  try {
    final library = _openLibrary();
    call = library.lookupFunction<_CallNative, _CallDart>('rw_call');
    free = library.lookupFunction<_FreeNative, _FreeDart>('rw_free');
  } catch (error) {
    startupError = error;
  }
  parent.send(receive.sendPort);
  receive.listen((dynamic message) {
    final id = message[0];
    Pointer<Utf8>? request;
    Pointer<Utf8>? response;
    try {
      if (startupError != null) throw startupError;
      request = (message[1] as String).toNativeUtf8();
      response = call!(request);
      if (response == nullptr) {
        throw const CoreException('Empty response from vault engine.');
      }
      parent.send([id, true, decodeCoreResponse(response.toDartString())]);
    } catch (error) {
      parent.send([
        id,
        false,
        error.toString(),
        error is CoreException ? error.code : 'bridge_error',
      ]);
    } finally {
      if (request != null) calloc.free(request);
      if (response != null && response != nullptr) free!(response);
    }
  });
}
