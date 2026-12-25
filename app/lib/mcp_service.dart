import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'core_bridge.dart';
import 'mac_file_access.dart';
import 'mcp_auto_type.dart';
import 'user_runtime.dart';
import 'vault_controller.dart';

typedef McpApproval =
    Future<bool> Function(String name, Future<void> cancelled);

class McpSession {
  McpSession._(this._socket, this.number);
  final int number;
  final Socket _socket;
  String? _name;
  String get name => _name ?? 'Unknown client';
  String get label => '$name · #$number';
  bool _approved = false;
}

/// Approval is held only by a live socket, for one specific unlocked KDBX.
/// All permission decisions and projections of vault fields happen in Rust.
class McpService extends ChangeNotifier {
  McpService(
    this.c,
    this.approve, {
    this.runtimeDirectory,
    McpAutoType? autoType,
  }) : _autoType = autoType ?? McpAutoType() {
    _vaultChanged();
    c.addListener(_vaultChanged);
  }
  final VaultController c;
  final McpApproval approve;
  final McpAutoType _autoType;
  bool _typing = false;
  bool _autoTypeEnabled = false;
  bool get autoTypeEnabled => _autoTypeEnabled;
  Future<bool> requestAccessibility() => _autoType.permission(prompt: true);

  Future<void> setAutoType(bool value) async {
    if (_disposed || !McpAutoType.supported || value == _autoTypeEnabled) {
      return;
    }
    _autoTypeEnabled = value;
    // A grant made before keyboard access was enabled cannot gain that capability.
    _revision++;
    _cancelPrompt();
    for (final client in _clients) {
      client._approved = false;
    }
    notifyListeners();
    await c.preferences?.setBool('mcpAutoType', value);
  }

  final Directory? runtimeDirectory;
  static bool get supported =>
      !MacFileAccess.sandboxed &&
      (Platform.isMacOS || Platform.isLinux || Platform.isWindows);
  static String get command =>
      '${File(Platform.resolvedExecutable).parent.path}/rw-pass-mcp${Platform.isWindows ? '.exe' : ''}';

  ServerSocket? _server;
  File? _endpoint;
  final _clients = <McpSession>{};
  Iterable<McpSession> get sessions => _clients.where((s) => s._approved);
  bool get enabled => _server != null;
  bool changing = false;
  String? error;
  bool _disposed = false;
  int _revision = 0;
  int _nextClient = 0;
  Object? _binding;
  Completer<void>? _pending;
  McpSession? _asking;
  void _vaultChanged() {
    final binding = (c.sessionRevision, c.vault?.sessionId, c.vault?.path);
    if (_binding == binding) return;
    _binding = binding;
    _revision++;
    for (final session in _clients) {
      session._approved = false;
    }
    _cancelPrompt();
    if (!_disposed) notifyListeners();
  }

  void _cancelPrompt() {
    _pending?.complete();
    _pending = null;
    _asking = null;
  }

  void revoke(McpSession session) {
    if (!_clients.remove(session)) return;
    if (_asking == session) _cancelPrompt();
    session._socket.destroy();
    if (!_disposed) notifyListeners();
  }

  Future<void> restore() async {
    _autoTypeEnabled =
        McpAutoType.supported && c.preferences?.getBool('mcpAutoType') == true;
    if (!_disposed &&
        supported &&
        c.preferences?.getBool('mcpEnabled') == true) {
      await setEnabled(true);
    }
  }

  Future<void> setEnabled(bool value) async {
    if (_disposed || changing || !supported) return;
    changing = true;
    error = null;
    notifyListeners();
    try {
      if (value && !enabled) await _start();
      if (!value) await _stop();
      if (!_disposed) await c.preferences?.setBool('mcpEnabled', value);
    } catch (_) {
      await _stop();
      error =
          'Cannot start MCP. Check for another running copy of RW Pass and try again.';
    } finally {
      changing = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _start() async {
    final dir = await userRuntimeDirectory(runtimeDirectory);
    final endpoint = File(
      '${dir.path}/mcp.${Platform.isWindows ? 'json' : 'sock'}',
    );
    final address = Platform.isWindows
        ? InternetAddress.loopbackIPv4
        : InternetAddress(endpoint.path, type: InternetAddressType.unix);
    final type = await FileSystemEntity.type(endpoint.path, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      if (type !=
          (Platform.isWindows
              ? FileSystemEntityType.file
              : FileSystemEntityType.unixDomainSock)) {
        throw StateError('Unexpected endpoint');
      }
      final port = Platform.isWindows
          ? jsonDecode(await endpoint.readAsString())['port'] as int
          : 0;
      Socket? other;
      try {
        other = await Socket.connect(
          address,
          port,
          timeout: const Duration(seconds: 2),
        );
      } on SocketException catch (e) {
        if (![61, 111, 10061].contains(e.osError?.errorCode)) rethrow;
        await endpoint.delete();
      }
      if (other != null) {
        other.destroy();
        throw StateError('Already running');
      }
    }
    if (_disposed) return;
    final server = await ServerSocket.bind(address, 0);
    final random = Random.secure();
    String token() =>
        base64UrlEncode(List.generate(32, (_) => random.nextInt(256)));
    final clientToken = token();
    final serverToken = token();
    try {
      if (Platform.isWindows) {
        await endpoint.writeAsString(
          jsonEncode({
            'port': server.port,
            'client': clientToken,
            'server': serverToken,
          }),
          flush: true,
        );
      }
      if (_disposed) {
        await server.close();
        await _remove(endpoint);
        return;
      }
      _server = server;
      _endpoint = endpoint;
      server.listen((socket) {
        if (_server != server || _clients.length >= 16) {
          socket.destroy();
          return;
        }
        final client = McpSession._(socket, ++_nextClient);
        _clients.add(client);
        _listen(client, clientToken, serverToken);
      }, onError: (Object _) => unawaited(_stop()));
    } catch (_) {
      await server.close();
      await _remove(endpoint);
      rethrow;
    }
  }

  void _listen(McpSession session, String clientToken, String serverToken) {
    final socket = session._socket;
    var authenticated = !Platform.isWindows;
    var working = false;
    var line = <int>[];
    final deadline = Timer(const Duration(seconds: 10), () => revoke(session));
    void close() {
      deadline.cancel();
      revoke(session);
    }

    socket.listen(
      (chunk) {
        try {
          for (final byte in chunk) {
            if (line.length > 262144 || working) return close();
            if (byte != 10) {
              line.add(byte);
              continue;
            }
            final message = utf8.decode(line);
            line = [];
            if (!authenticated) {
              if (message != clientToken) return close();
              authenticated = true;
              socket.writeln(serverToken);
            } else if (message == 'ping') {
              deadline.cancel();
              socket.writeln('pong');
            } else {
              deadline.cancel();
              working = true;
              unawaited(
                _request(session, message).then((_) {
                  working = false;
                }, onError: (Object _) => close()),
              );
            }
          }
        } catch (_) {
          close();
        }
      },
      onDone: close,
      onError: (Object _) => close(),
      cancelOnError: true,
    );
    unawaited(
      socket.done.catchError((Object _) {
        close();
      }),
    );
  }

  Future<void> _request(McpSession client, String message) async {
    final decoded = jsonDecode(message);
    if (decoded is! List ||
        decoded.length != 3 ||
        decoded[0] is! String ||
        decoded[2] is! Map<String, dynamic> ||
        !const {
          'search_entries',
          'list_folders',
          'get_entry',
          'get_totp',
          'create_entry',
          'auto_type',
        }.contains(decoded[1])) {
      client._socket.writeln('{"error":"Invalid tool request."}');
      return;
    }
    final name = (decoded[0] as String)
        .replaceAll(RegExp(r'[^a-zA-Z0-9 ._+/-]'), '_')
        .trim();
    if (name.length > 80 ||
        name.isEmpty ||
        client._name != null && name != client._name) {
      return revoke(client);
    }
    client._name = name;
    final revision = _revision;
    final sessionId = c.vault?.sessionId;
    bool connected() => !_disposed && enabled && _clients.contains(client);
    bool valid() =>
        connected() &&
        _revision == revision &&
        sessionId != null &&
        c.vault?.sessionId == sessionId;
    void fail(String error) {
      if (connected()) client._socket.writeln(jsonEncode({'error': error}));
    }

    const expired = 'Session ended. Unlock RW Pass and request access again.';
    if (!valid()) return fail(expired);
    final typing = decoded[1] == 'auto_type';
    if (typing && !_autoTypeEnabled) {
      return fail('Enable Auto-Type in RW Pass Settings → MCP on macOS.');
    }
    if (c.busy || _typing || _pending != null) {
      return fail('RW Pass is busy. Try again.');
    }
    if (!client._approved) {
      final prompt = Completer<void>();
      _asking = client;
      _pending = prompt;
      bool granted = false;
      try {
        granted = await Future.any([
          approve(client.label, prompt.future),
          prompt.future.then((_) => false),
        ]).timeout(const Duration(seconds: 60), onTimeout: () => false);
      } finally {
        if (_pending == prompt) _cancelPrompt();
      }
      if (!valid()) return fail(expired);
      if (!granted) return fail('Access denied.');
      client._approved = true;
      notifyListeners();
      // The approval dialog took the focus away from the destination.
      if (typing) {
        return fail(
          'Session approved. No keys sent. Focus the target field before requesting Auto-Type.',
        );
      }
    }
    if (!valid() || c.busy) return fail('Vault unavailable. Try again.');
    final tool = decoded[1] as String;
    final args = {
      'session_id': sessionId,
      'tool': tool,
      'arguments': decoded[2],
    };
    final operation = c.operationRevision;
    try {
      dynamic result;
      if (typing) {
        _typing = true;
        bool current() =>
            valid() &&
            client._approved &&
            !c.busy &&
            _autoTypeEnabled &&
            c.operationRevision == operation;
        try {
          if (!await _autoType.permission()) {
            return fail(
              'Allow RW Pass in macOS Privacy & Security → Accessibility.',
            );
          }
          if (!current()) return fail(expired);
          final plan = await c.core.call('mcp_auto_type', args);
          if (!await _autoType.send(plan, current)) {
            return fail(
              'Auto-Type stopped. Check the focused field and HTTPS origin. Partial input is possible. Do not retry automatically.',
            );
          }
          result = {'sent': true};
        } on CoreException catch (e) {
          if (e.code == 'auto_type_expiring') {
            return fail('Code expiring. No keys sent. Wait for the next code.');
          }
          return fail(
            'Check entry access, HTTPS URL, pattern and required fields.',
          );
        } finally {
          _typing = false;
        }
      } else if (tool == 'create_entry') {
        final epoch = c.sessionRevision;
        final ok = await c.run(() async {
          if (!valid()) throw const CoreException(expired);
          result = await c.core.call('mcp_call', args);
          if (epoch != c.sessionRevision) return;
          await c.accept(
            await c.core.call('list'),
            epoch: epoch,
            resetIdle: false,
          );
          c.notifyLocalSave(session: epoch, path: c.vault?.path);
        }, reportError: false);
        if (!ok) {
          return fail(
            'Could not confirm creation. Check RW Pass before retrying.',
          );
        }
      } else {
        result = await c.core.call('mcp_call', args);
        if (operation != c.operationRevision) {
          return fail('Vault changed. Try again.');
        }
      }
      if (!valid() || !client._approved) return fail(expired);
      final reply = utf8.encode('${jsonEncode({'result': result})}\n');
      if (reply.length > 4 * 1024 * 1024) {
        return fail('Result too large. Narrow your search.');
      }
      client._socket.add(reply);
    } catch (_) {
      fail('Item unavailable or invalid arguments.');
    }
  }

  Future<bool> setAccess(String kind, String id, String mode) =>
      _saveAccess({'kind': kind, 'id': id, 'mode': mode});

  Future<bool> saveEntry(Map<String, dynamic> entry, String mode) =>
      _saveAccess({'kind': 'entry', 'entry': entry, 'mode': mode});

  Future<bool> _saveAccess(Map<String, dynamic> change) {
    final epoch = c.sessionRevision;
    final vault = c.vault;
    if (vault?.sessionId == null) return Future.value(false);
    return c.run(() async {
      await c.accept(
        await c.core.call('mcp_access', {
          'session_id': vault!.sessionId,
          ...change,
        }),
        epoch: epoch,
      );
      c.notifyLocalSave(session: epoch, path: vault.path);
    });
  }

  Future<void> _remove(File endpoint) async {
    try {
      await endpoint.delete();
    } on FileSystemException {
      // The OS may already have removed the socket.
    }
  }

  Future<void> _stop() async {
    final server = _server;
    _server = null;
    final endpoint = _endpoint;
    _endpoint = null;
    for (final client in _clients.toList()) {
      revoke(client);
    }
    await server?.close();
    if (endpoint != null) await _remove(endpoint);
  }

  @override
  void dispose() {
    _disposed = true;
    c.removeListener(_vaultChanged);
    unawaited(_stop());
    super.dispose();
  }
}
