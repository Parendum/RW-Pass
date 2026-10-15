import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import '../app/lib/browser_bridge.dart';

Future<Map<String, dynamic>> request(String origin) async {
  final process = await Process.start(
    'browser/host/target/release/rw-pass-browser-host',
    [],
  );
  final body = utf8.encode(jsonEncode({'op': 'fill', 'origin': origin}));
  final prefix = ByteData(4)..setUint32(0, body.length, Endian.host);
  process.stdin.add([...prefix.buffer.asUint8List(), ...body]);
  await process.stdin.close();
  final error = process.stderr.transform(utf8.decoder).join();
  final bytes = await process.stdout.fold<List<int>>(
    [],
    (previous, next) => previous..addAll(next),
  );
  assert(await process.exitCode == 0, await error);
  assert(bytes.length >= 4);
  final length = ByteData.sublistView(
    Uint8List.fromList(bytes),
    0,
    4,
  ).getUint32(0, Endian.host);
  assert(length == bytes.length - 4);
  return jsonDecode(utf8.decode(bytes.sublist(4))) as Map<String, dynamic>;
}

Future<Map<String, dynamic>> loopbackRequest(
  Map<String, dynamic> descriptor, {
  bool valid = true,
}) async {
  final socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    descriptor['port'] as int,
  );
  socket.writeln(
    jsonEncode({
      'op': 'fill',
      'origin': 'https://example.org',
      'token': valid ? descriptor['token'] : 'invalid',
    }),
  );
  await socket.flush();
  final line = await socket
      .cast<List<int>>()
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .first;
  socket.destroy();
  return jsonDecode(line) as Map<String, dynamic>;
}

Future<void> main() async {
  assert(
    BrowserBridge.matchesOrigin(
      'https://example.org/login',
      'https://example.org',
    ),
  );
  assert(
    !BrowserBridge.matchesOrigin(
      'https://example.org.evil.test',
      'https://example.org',
    ),
  );
  assert(
    !BrowserBridge.matchesOrigin('http://example.org', 'https://example.org'),
  );
  assert(
    !BrowserBridge.matchesOrigin(
      'https://example.org:8443',
      'https://example.org',
    ),
  );
  assert(
    !BrowserBridge.matchesOrigin(
      'https://user@example.org',
      'https://example.org',
    ),
  );
  final bridge = BrowserBridge();
  var approvals = 0;
  await bridge.start(
    onFill: (origin) async {
      approvals++;
      return {
        'url': 'https://example.org/login',
        'username': 'smoke-user',
        'password': 'smoke-only',
      };
    },
  );
  final result = await request('https://example.org');
  assert(
    approvals == 1 &&
        result['ok'] == true &&
        result['data']['password'] == 'smoke-only',
  );
  final wrongOrigin = await request('https://evil.test');
  assert(wrongOrigin['ok'] == false && wrongOrigin['data'] == null);
  final malformed = await request('javascript:alert(1)');
  assert(malformed['ok'] == false && approvals == 2);
  await bridge.stop();
  final locked = await request('https://example.org');
  assert(locked['ok'] == false && locked['data'] == null);
  await bridge.start(
    onFill: (origin) async {
      await bridge.stop();
      return {
        'url': origin,
        'username': 'smoke-user',
        'password': 'must-not-leak',
      };
    },
  );
  final lockRace = await request('https://example.org');
  assert(lockRace['ok'] == false && lockRace['data'] == null);
  final starting = bridge.start(onFill: (_) async => null);
  await bridge.stop();
  await starting;
  assert(!bridge.running);
  final loopback = BrowserBridge(useLoopback: true);
  var loopbackApprovals = 0;
  await loopback.start(
    onFill: (_) async {
      loopbackApprovals++;
      return {
        'url': 'https://example.org',
        'username': 'test-user',
        'password': 'test-only',
      };
    },
  );
  final descriptorPath =
      '${Platform.environment['HOME']}/.rw-pass/runtime/browser.json';
  final descriptor =
      jsonDecode(await File(descriptorPath).readAsString())
          as Map<String, dynamic>;
  final badToken = await loopbackRequest(descriptor, valid: false);
  assert(badToken['ok'] == false && loopbackApprovals == 0);
  final goodToken = await loopbackRequest(descriptor);
  assert(goodToken['ok'] == true && loopbackApprovals == 1);
  await loopback.stop();
  assert(!await File(descriptorPath).exists());
  stdout.writeln(
    'Browser host → app approval passed; cross-origin, invalid-origin, locked and lock-race requests denied.',
  );
}
