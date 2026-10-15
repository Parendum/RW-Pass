import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:rw_pass/browser_bridge.dart';
import 'package:rw_pass/browser_extension.dart';

Future<Map<String, dynamic>> exchange(
  Map<String, dynamic> descriptor,
  Map<String, dynamic> message,
) async {
  final socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    descriptor['port'] as int,
  );
  socket.writeln(jsonEncode({...message, 'token': descriptor['token']}));
  await socket.flush();
  try {
    return Map<String, dynamic>.from(
      jsonDecode(
            await socket
                .cast<List<int>>()
                .transform(utf8.decoder)
                .transform(const LineSplitter())
                .first,
          )
          as Map,
    );
  } finally {
    socket.destroy();
  }
}

Future<Map<String, dynamic>> descriptor(Directory temp) async =>
    Map<String, dynamic>.from(
      jsonDecode(await File('${temp.path}/runtime/browser.json').readAsString())
          as Map,
    );
const official = {
  'op': 'keepassxc',
  'request': {'action': 'get-logins'},
};

void main() {
  test('only explicit validated unlock requests raise a locked app', () async {
    final temp = await Directory.systemTemp.createTemp('rwp-bridge-unlock-');
    final bridge = BrowserBridge(
      useLoopback: true,
      runtimeDirectory: Directory('${temp.path}/runtime'),
    );
    addTearDown(() async {
      await bridge.stop();
      await temp.delete(recursive: true);
    });
    var raised = 0;
    await bridge.start(
      extension: BrowserExtension.both,
      onUnlockRequested: () async {
        raised++;
      },
      onFill: (_) async => null,
      onKeePassxc: (_, _) async => throw const BrowserRequestError(
        'vault_locked',
        'Unlock the vault first.',
      ),
    );
    final address = await descriptor(temp);
    for (final flag in [null, false, 'true', true]) {
      final response = await exchange(address, {
        'op': 'keepassxc',
        'request': {'action': 'get-databasehash'},
        if (flag != null) 'requestUnlock': flag,
      });
      expect(response['code'], 'vault_locked');
      expect(response.containsKey('data'), isFalse);
    }
    expect(raised, 1);
    await exchange(address, {...official, 'requestUnlock': true});
    await exchange(address, {
      'op': 'keepassxc',
      'request': [],
      'requestUnlock': true,
    });
    await exchange(address, {
      'op': 'fill',
      'origin': 'file:///tmp',
      'requestUnlock': true,
    });
    await exchange(
      {...address, 'token': 'wrong'},
      {
        'op': 'keepassxc',
        'request': {'action': 'get-databasehash'},
        'requestUnlock': true,
      },
    );
    expect(raised, 1);
    await exchange(address, {
      'op': 'fill',
      'origin': 'https://example.org',
      'requestUnlock': true,
    });
    expect(raised, 2);
    await bridge.stop();
    await bridge.start(
      extension: BrowserExtension.rwPass,
      onUnlockRequested: () async {
        raised++;
      },
      onFill: (_) async => null,
    );
    await exchange(await descriptor(temp), {
      'op': 'keepassxc',
      'request': {'action': 'get-databasehash'},
      'requestUnlock': true,
    });
    expect(raised, 2);
  });
  for (final mode in BrowserExtension.values) {
    test(
      'socket dispatch gates own and official protocols for ${mode.id}',
      () async {
        final temp = await Directory.systemTemp.createTemp('rwp-bridge-mode-');
        final bridge = BrowserBridge(
          useLoopback: true,
          runtimeDirectory: Directory('${temp.path}/runtime'),
        );
        addTearDown(() async {
          await bridge.stop();
          await temp.delete(recursive: true);
        });
        var own = 0;
        var compatible = 0;
        await bridge.start(
          extension: mode,
          onFill: (origin) async {
            own++;
            return {
              'url': origin,
              'username': 'qa',
              'password': 'APPROVED_FIXTURE',
            };
          },
          onKeePassxc: (request, association) async {
            compatible++;
            return {
              'success': 'true',
              'action': request['action'],
              'hash': 'fixture-hash',
            };
          },
        );
        final address = await descriptor(temp);
        expect(
          (await exchange(address, {
            'op': 'fill',
            'origin': 'https://example.org',
          }))['ok'],
          mode.allowsRwPass,
        );
        expect(own, mode.allowsRwPass ? 1 : 0);
        final response = await exchange(address, official);
        expect(response['ok'], mode.allowsKeePassxc);
        expect(compatible, mode.allowsKeePassxc ? 1 : 0);
        if (!mode.allowsKeePassxc) expect(response['code'], 'browser_disabled');
      },
    );
  }
  test(
    'save supports bounded larger frames and rejects malformed official envelope',
    () async {
      final temp = await Directory.systemTemp.createTemp('rwp-bridge-size-');
      final bridge = BrowserBridge(
        useLoopback: true,
        runtimeDirectory: Directory('${temp.path}/runtime'),
      );
      addTearDown(() async {
        await bridge.stop();
        await temp.delete(recursive: true);
      });
      var length = 0;
      await bridge.start(
        extension: BrowserExtension.both,
        onFill: (_) async => null,
        onKeePassxc: (request, association) async {
          length = (request['password'] as String).length;
          expect(association, {'id': 'id', 'key': 'key'});
          return {'success': 'true'};
        },
      );
      final address = await descriptor(temp);
      expect(
        (await exchange(address, {
          'op': 'keepassxc',
          'request': {'action': 'set-login', 'password': 'x' * 16000},
          'association': {'id': 'id', 'key': 'key'},
        }))['ok'],
        isTrue,
      );
      expect(length, 16000);
      expect(
        (await exchange(address, {
          'op': 'keepassxc',
          'request': [],
          'association': null,
        }))['code'],
        'invalid_request',
      );
      expect((await exchange(address, {'op': 'unexpected-op'}))['ok'], isFalse);
    },
  );
  test(
    'busy code is explicit and old completion cannot clear newer request ownership',
    () async {
      final temp = await Directory.systemTemp.createTemp('rwp-bridge-busy-');
      final bridge = BrowserBridge(
        useLoopback: true,
        runtimeDirectory: Directory('${temp.path}/runtime'),
      );
      addTearDown(() async {
        await bridge.stop();
        await temp.delete(recursive: true);
      });
      final old = Completer<Map<String, dynamic>>();
      var callbacks = 0;
      await bridge.start(
        extension: BrowserExtension.both,
        onFill: (_) async => null,
        onKeePassxc: (_, _) {
          callbacks++;
          return old.future;
        },
      );
      var address = await descriptor(temp);
      final first = exchange(
        address,
        official,
      ).then<Object?>((value) => value, onError: (Object _) => null);
      while (callbacks == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(
        (await exchange(address, {
          'op': 'keepassxc',
          'request': {'action': 'get-databasehash'},
        }))['code'],
        'browser_busy',
      );
      await bridge.stop();
      final current = Completer<Map<String, dynamic>>();
      await bridge.start(
        extension: BrowserExtension.both,
        onFill: (_) async => null,
        onKeePassxc: (_, _) {
          callbacks++;
          return current.future;
        },
      );
      address = await descriptor(temp);
      final second = exchange(address, official);
      while (callbacks < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      old.complete({'success': 'true', 'password': 'MUST_NOT_ESCAPE'});
      await first;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(
        (await exchange(address, {
          'op': 'fill',
          'origin': 'https://example.org',
        }))['code'],
        'browser_busy',
      );
      current.complete({'success': 'true'});
      expect((await second)['ok'], isTrue);
    },
  );
  test(
    'official transport timeout is bounded without credential release',
    () async {
      final temp = await Directory.systemTemp.createTemp('rwp-bridge-expiry-');
      final bridge = BrowserBridge(
        useLoopback: true,
        runtimeDirectory: Directory('${temp.path}/runtime'),
        requestTimeout: const Duration(milliseconds: 20),
      );
      addTearDown(() async {
        await bridge.stop();
        await temp.delete(recursive: true);
      });
      final pending = Completer<Map<String, dynamic>>();
      await bridge.start(
        extension: BrowserExtension.keepassxc,
        onFill: (_) async => null,
        onKeePassxc: (_, _) => pending.future,
      );
      final response = await exchange(await descriptor(temp), official);
      expect(response['code'], 'request_expired');
      expect(response.containsKey('data'), isFalse);
      pending.complete({'password': 'MUST_NOT_ESCAPE'});
    },
  );
  for (final reject in [false, true]) {
    test(
      'disconnected client releases slot without sink errors ($reject)',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'rwp-bridge-closed-',
        );
        final bridge = BrowserBridge(
          useLoopback: true,
          runtimeDirectory: Directory('${temp.path}/runtime'),
        );
        addTearDown(() async {
          await bridge.stop();
          await temp.delete(recursive: true);
        });
        final entered = Completer<void>();
        final pending = Completer<Map<String, dynamic>>();
        await bridge.start(
          extension: BrowserExtension.keepassxc,
          onFill: (_) async => null,
          onKeePassxc: (_, _) {
            if (!entered.isCompleted) {
              entered.complete();
              return pending.future;
            }
            return Future.value({'success': 'true', 'hash': 'still-available'});
          },
        );
        final address = await descriptor(temp);
        final abandoned = await Socket.connect(
          InternetAddress.loopbackIPv4,
          address['port'] as int,
        );
        unawaited(abandoned.done.catchError((Object _) {}));
        abandoned.writeln(jsonEncode({...official, 'token': address['token']}));
        await abandoned.flush();
        await entered.future;
        abandoned.destroy();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (reject) {
          pending.completeError(
            const BrowserRequestError('request_cancelled', 'Declined'),
          );
        } else {
          // Force a buffered write rather than relying on a tiny TCP packet.
          pending.complete({'success': 'true', 'payload': 'x' * 1048576});
        }
        Map<String, dynamic>? next;
        for (var i = 0; i < 100; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          next = await exchange(address, official);
          if (next['ok'] == true) break;
        }
        expect(next?['ok'], isTrue);
        expect((next!['data'] as Map)['hash'], 'still-available');
      },
    );
  }
}
