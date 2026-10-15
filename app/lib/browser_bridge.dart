import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'browser_extension.dart';

typedef KeePassxcRequest =
    Future<Map<String, dynamic>> Function(
      Map<String, dynamic> request,
      Map<String, dynamic>? association,
    );

/// A local, user-only bridge. Every fill requires approval in the unlocked app.
/// Only the selected credential crosses the socket, after exact origin matching.
class BrowserBridge {
  BrowserBridge({
    bool? useLoopback,
    Directory? runtimeDirectory,
    this.requestTimeout = const Duration(seconds: 55),
  }) : _loopback = useLoopback ?? Platform.isWindows,
       _runtimeDirectory = runtimeDirectory;
  final Directory? _runtimeDirectory;
  final Duration requestTimeout;
  final bool _loopback;
  String? _sessionToken;
  ServerSocket? _server;
  String? _socketPath;
  int? _busyOwner;
  int _requestSerial = 0;
  int _generation = 0;
  Future<void> _lifecycle = Future<void>.value();

  Future<void> _enqueue(Future<void> Function() action) {
    final result = _lifecycle.then((_) => action());
    _lifecycle = result.catchError((Object _) {});
    return result;
  }

  final Set<Socket> _clients = {};
  bool get running => _server != null;

  Future<void> start({
    required Future<Map<String, dynamic>?> Function(String origin) onFill,
    KeePassxcRequest? onKeePassxc,
    Future<void> Function()? onUnlockRequested,
    BrowserExtension extension = BrowserExtension.rwPass,
  }) {
    if (running ||
        !(Platform.isLinux || Platform.isMacOS || Platform.isWindows)) {
      return Future<void>.value();
    }
    final generation = ++_generation;
    return _enqueue(() async {
      if (generation != _generation) return;
      final home =
          Platform.environment[Platform.isWindows ? 'LOCALAPPDATA' : 'HOME'];
      if (home == null) throw StateError('Home directory is unavailable.');
      final parent =
          _runtimeDirectory?.parent ??
          Directory(Platform.isWindows ? '$home/RWPass' : '$home/.rw-pass');
      final directory =
          _runtimeDirectory ?? Directory('${parent.path}/runtime');
      for (final folder in [parent, directory]) {
        final type = await FileSystemEntity.type(
          folder.path,
          followLinks: false,
        );
        if (type != FileSystemEntityType.notFound &&
            type != FileSystemEntityType.directory) {
          throw StateError(
            'Browser socket directory must be a real directory.',
          );
        }
        await folder.create();
        await _protectDirectory(folder);
      }
      if (_loopback) {
        await _startLoopback(
          directory,
          generation,
          onFill,
          onKeePassxc,
          onUnlockRequested,
          extension,
        );
        return;
      }
      final socketPath = '${directory.path}/browser.sock';
      if (await FileSystemEntity.type(socketPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        // Never steal the bridge from another live instance.
        Socket? existing;
        try {
          existing = await Socket.connect(
            InternetAddress(socketPath, type: InternetAddressType.unix),
            0,
          ).timeout(const Duration(seconds: 1));
        } on SocketException {
          await File(socketPath).delete();
        }
        if (existing != null) {
          existing.destroy();
          throw StateError(
            'Browser integration is already active in another RW Pass window.',
          );
        }
      }
      if (generation != _generation) return;
      final server = await ServerSocket.bind(
        InternetAddress(socketPath, type: InternetAddressType.unix),
        0,
      );
      if (generation != _generation) {
        await server.close();
        if (await FileSystemEntity.type(socketPath, followLinks: false) !=
            FileSystemEntityType.notFound) {
          await File(socketPath).delete();
        }
        return;
      }
      _socketPath = socketPath;
      _server = server;
      server.listen(
        (socket) => _handle(
          socket,
          generation,
          onFill,
          onKeePassxc,
          onUnlockRequested,
          extension,
        ),
      );
    });
  }

  Future<void> _protectDirectory(Directory directory) async {
    if (Platform.isWindows) {
      // Replace the DACL with an explicit current-user-only rule. Do not rely
      // on inherited profile permissions or leave preexisting broad ACEs.
      const script = r"""
$ErrorActionPreference = 'Stop'
$sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
$acl = New-Object System.Security.AccessControl.DirectorySecurity
$acl.SetAccessRuleProtection($true, $false)
$acl.SetOwner($sid)
$rule = New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')
$acl.AddAccessRule($rule)
Set-Acl -LiteralPath $env:RW_PASS_BROWSER_DIRECTORY -AclObject $acl
""";
      final system = Platform.environment['SystemRoot'];
      if (system == null) {
        throw StateError('Windows system directory is unavailable.');
      }
      final result = await Process.run(
        '$system/System32/WindowsPowerShell/v1.0/powershell.exe',
        ['-NoProfile', '-NonInteractive', '-Command', script],
        environment: {'RW_PASS_BROWSER_DIRECTORY': directory.path},
      );
      if (result.exitCode != 0) {
        throw StateError('Cannot protect browser connection metadata.');
      }
    } else {
      final result = await Process.run('/bin/chmod', ['700', directory.path]);
      if (result.exitCode != 0) {
        throw StateError('Cannot protect browser socket directory.');
      }
    }
  }

  Future<void> _startLoopback(
    Directory directory,
    int generation,
    Future<Map<String, dynamic>?> Function(String origin) onFill,
    KeePassxcRequest? onKeePassxc,
    Future<void> Function()? onUnlockRequested,
    BrowserExtension extension,
  ) async {
    final descriptor = File('${directory.path}/browser.json');
    if (await descriptor.exists()) {
      final old =
          jsonDecode(await descriptor.readAsString()) as Map<String, dynamic>;
      Socket? existing;
      try {
        existing = await Socket.connect(
          InternetAddress.loopbackIPv4,
          old['port'] as int,
        ).timeout(const Duration(seconds: 1));
      } on SocketException {
        /* Stale descriptor after an interrupted app. */
      }
      if (existing != null) {
        existing.destroy();
        throw StateError(
          'Browser integration is active in another RW Pass window.',
        );
      }
      await descriptor.delete();
    }
    if (generation != _generation) return;
    final random = Random.secure();
    final token = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    try {
      if (generation != _generation) {
        await server.close();
        return;
      }
      await descriptor.writeAsString(
        jsonEncode({'port': server.port, 'token': token}),
        flush: true,
      );
      if (generation != _generation) {
        await server.close();
        await descriptor.delete();
        return;
      }
      _sessionToken = token;
      _socketPath = descriptor.path;
      _server = server;
      server.listen(
        (socket) => _handle(
          socket,
          generation,
          onFill,
          onKeePassxc,
          onUnlockRequested,
          extension,
        ),
      );
    } catch (_) {
      await server.close();
      if (await descriptor.exists()) await descriptor.delete();
      rethrow;
    }
  }

  bool _validToken(dynamic candidate) {
    final expected = _sessionToken;
    if (candidate is! String ||
        expected == null ||
        candidate.length != expected.length) {
      return false;
    }
    var difference = 0;
    for (var i = 0; i < expected.length; i++) {
      difference |= candidate.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    return difference == 0;
  }

  Future<void> _handle(
    Socket socket,
    int generation,
    Future<Map<String, dynamic>?> Function(String origin) onFill,
    KeePassxcRequest? onKeePassxc,
    Future<void> Function()? onUnlockRequested,
    BrowserExtension extension,
  ) async {
    _clients.add(socket);
    // Peer disconnects can fail the buffered sink asynchronously, including
    // after a response flush. Observe its completion for every accepted client.
    unawaited(socket.done.catchError((Object _) {}));
    final owner = ++_requestSerial;
    Map<String, dynamic>? decoded;
    var responseStarted = false;
    Future<void> respond(Map<String, dynamic> response) async {
      final encoded = jsonEncode(response);
      if (responseStarted) return;
      // Never send a second response if the first write or flush fails.
      responseStarted = true;
      socket.writeln(encoded);
      await socket.flush();
    }

    try {
      if (generation != _generation || _server == null) {
        throw StateError('The vault was locked.');
      }
      if (_busyOwner != null) {
        throw const BrowserRequestError(
          'browser_busy',
          'Another request is awaiting approval.',
        );
      }
      _busyOwner = owner;
      final bytes = <int>[];
      String? line;
      await for (final chunk in socket.timeout(const Duration(seconds: 5))) {
        bytes.addAll(chunk);
        if (bytes.length > 262144) throw StateError('Request is too large.');
        final end = bytes.indexOf(10);
        if (end >= 0) {
          line = utf8.decode(bytes.sublist(0, end));
          break;
        }
      }
      if (line == null) throw StateError('Incomplete request.');
      final request = jsonDecode(line) as Map<String, dynamic>;
      decoded = request;
      bytes.clear();
      if (_loopback && !_validToken(request['token'])) {
        throw StateError('Browser session authentication failed.');
      }
      Map<String, dynamic> data;
      if (request['op'] == 'keepassxc') {
        if (!extension.allowsKeePassxc || onKeePassxc == null) {
          throw const BrowserRequestError(
            'browser_disabled',
            'KeePassXC-Browser is not enabled in RW Pass settings.',
          );
        }
        if (request['request'] is! Map ||
            (request['association'] != null &&
                request['association'] is! Map)) {
          throw const BrowserRequestError(
            'invalid_request',
            'Invalid KeePassXC-Browser request.',
          );
        }
        final protocol = Map<String, dynamic>.from(request['request'] as Map);
        final association = request['association'] == null
            ? null
            : Map<String, dynamic>.from(request['association'] as Map);
        if (protocol['action'] is! String ||
            (association != null &&
                (association['id'] is! String ||
                    association['key'] is! String))) {
          throw const BrowserRequestError(
            'invalid_request',
            'Invalid browser action or connection identity.',
          );
        }
        try {
          // Only an explicit, authenticated native-host request may raise the
          // window. Status polling must remain silent while the vault is locked.
          if (request['requestUnlock'] == true &&
              protocol['action'] == 'get-databasehash') {
            await onUnlockRequested?.call();
          }
          data = await onKeePassxc(
            protocol,
            association,
          ).timeout(requestTimeout);
        } finally {
          protocol.clear();
          association?.clear();
        }
      } else if (request['op'] == 'fill') {
        if (!extension.allowsRwPass) {
          throw const BrowserRequestError(
            'browser_disabled',
            'The RW Pass extension is not enabled in settings.',
          );
        }
        final requested = request['origin'];
        if (requested is! String || !isWebOrigin(requested)) {
          throw StateError('Invalid website origin.');
        }
        if (request['requestUnlock'] == true) {
          await onUnlockRequested?.call();
        }
        final result = await onFill(
          requested,
        ).timeout(const Duration(seconds: 60));
        if (result == null) throw StateError('Request declined.');
        if (!matchesOrigin(result['url'] as String? ?? '', requested)) {
          throw StateError('The selected login belongs to another website.');
        }
        data = {
          'username': result['username'] ?? '',
          'password': result['password'] ?? '',
        };
      } else {
        throw StateError('Unsupported request.');
      }
      if (generation != _generation || _server == null) {
        throw StateError('The vault was locked.');
      }
      await respond({'ok': true, 'data': data});
    } catch (error) {
      try {
        final message = error is BrowserRequestError
            ? error.message
            : error is StateError
            ? error.message
            : error is TimeoutException
            ? 'Browser request expired. Try again.'
            : 'Browser request could not be completed.';
        if (!responseStarted) {
          await respond({
            'ok': false,
            'errorCode': error is BrowserRequestError
                ? error.code
                : error is TimeoutException
                ? 'request_expired'
                : 'request_failed',
            'code': error is BrowserRequestError
                ? error.code
                : error is TimeoutException
                ? 'request_expired'
                : 'request_failed',
            'error': message,
          });
        }
      } catch (_) {
        /* Client closed or app locked. */
      }
    } finally {
      _clients.remove(socket);
      socket.destroy();
      decoded?.clear();
      if (_busyOwner == owner) _busyOwner = null;
    }
  }

  static bool isWebOrigin(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        ['https', 'http'].contains(uri.scheme) &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        (uri.path.isEmpty || uri.path == '/') &&
        uri.origin == value;
  }

  static bool matchesOrigin(String url, String origin) {
    final uri = Uri.tryParse(url);
    return isWebOrigin(origin) &&
        uri != null &&
        ['https', 'http'].contains(uri.scheme) &&
        uri.userInfo.isEmpty &&
        uri.host.isNotEmpty &&
        uri.origin == origin;
  }

  Future<void> stop() {
    ++_generation;
    _busyOwner = null;
    _sessionToken = null;
    for (final client in _clients.toList()) {
      client.destroy();
    }
    return _enqueue(() async {
      final server = _server;
      _server = null;
      await server?.close();
      for (final client in _clients.toList()) {
        client.destroy();
      }
      _clients.clear();
      final path = _socketPath;
      _socketPath = null;
      if (path != null &&
          await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.notFound) {
        await File(path).delete();
      }
    });
  }
}
