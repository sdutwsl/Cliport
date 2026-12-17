import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cliport/bridge/api.dart' as native;
import 'package:cliport/bridge/frb_generated.dart';
import 'package:cliport/client.dart' show Json;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';

Future<dynamic> mobile(Json request) async {
  final result =
      jsonDecode(await native.invoke(payload: jsonEncode(request))) as Json;
  if (result['error'] != null) throw StateError(result['error'] as String);
  return result['result'];
}

Future<Json> waitFor(
  Future<dynamic> Function() read,
  bool Function(Json) done,
) async {
  for (var n = 0; n < 100; n++) {
    final status = await read() as Json;
    if (done(status)) return status;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw TimeoutException('Rust peer did not reach the expected state');
}

void main() {
  final library = Platform.environment['CLIPORT_FFI'];
  final binary = Platform.environment['CLIPORT_BIN'];
  test(
    'mobile FFI pairs with an isolated desktop daemon and keeps its identity',
    () async {
      final root = await Directory.systemTemp.createTemp('cliport-bridge-');
      addTearDown(() => root.delete(recursive: true));
      await RustLib.init(externalLibrary: ExternalLibrary.open(library!));
      addTearDown(() async {
        await mobile({'op': 'stop'});
        RustLib.dispose();
      });
      final start = {
        'op': 'start',
        'config': {
          'dir': '${root.path}/mobile',
          'name': 'Mobile',
          'platform': 'Android',
          'mdns': false,
          'text_only': true,
        },
      };
      final self = await mobile(start) as Json;
      expect(self['mdns'], isFalse);
      final args = ['--data-dir', '${root.path}/desktop'];
      final daemon = await Process.start(
        binary!,
        [...args, 'daemon', '--headless', '--no-mdns'],
        environment: const {},
        includeParentEnvironment: false,
      );
      addTearDown(() async {
        daemon.kill();
        await daemon.exitCode;
      });
      Future<dynamic> remote(Json message) async {
        final process = await Process.start(binary, [...args, 'rpc']);
        process.stdin.add(utf8.encode(jsonEncode(message)));
        await process.stdin.close();
        final out = await utf8.decoder.bind(process.stdout).join();
        final err = await utf8.decoder.bind(process.stderr).join();
        if (await process.exitCode != 0) throw StateError(err);
        return jsonDecode(out);
      }

      final control = File('${root.path}/desktop/control');
      await waitFor(
        () async => {'ready': await control.exists()},
        (s) => s['ready'] == true,
      );
      final other = await remote({'op': 'status'}) as Json;
      await mobile({
        'op': 'pair',
        'id': other['id'],
        'address': '127.0.0.1:${other['port']}',
      });
      bool pending(Json s) => (s['pending'] as List).isNotEmpty;
      final a = await waitFor(() => mobile({'op': 'status'}), pending);
      final b = await waitFor(() => remote({'op': 'status'}), pending);
      final code = a['pending'][0]['code'];
      expect(code, b['pending'][0]['code']);
      final online = mobile({
        'op': 'wait_for_change',
        'revision': null,
        'paused': false,
        'online': 0,
      });
      await mobile({'op': 'approve', 'id': other['id'], 'code': code});
      await remote({'op': 'approve', 'id': self['id'], 'code': code});
      bool connected(Json s) =>
          (s['trusted'] as List).isNotEmpty &&
          s['trusted'][0]['online'] == true;
      final linked = await online.timeout(const Duration(seconds: 5)) as Json;
      expect(connected(linked), isTrue);
      expect(linked['revision'], isNull);
      await waitFor(() => remote({'op': 'status'}), connected);
      final ack = await mobile({'op': 'send', 'text': '来自手机 🧋'}) as Json;
      expect(ack['delivered'], 1);
      expect((await remote({'op': 'read'}))['text'], '来自手机 🧋');
      final before = await mobile({'op': 'status'}) as Json;
      final wake = mobile({
        'op': 'wait_for_change',
        'revision': before['revision'],
        'paused': false,
      });
      await remote({'op': 'send', 'text': '你好，桌面'});
      final received = await wake.timeout(const Duration(seconds: 5)) as Json;
      expect(received['revision'], startsWith("${other['id']}/"));
      expect(received['received'], 1);
      await mobile({'op': 'network_changed'});
      expect((await mobile({'op': 'read'}))['text'], '你好，桌面');
      await expectLater(
        mobile({'op': 'send', 'text': '123456'}),
        throwsStateError,
      );
      expect(await mobile({'op': 'history'}), isEmpty);
      final paused = mobile({
        'op': 'wait_for_change',
        'revision': received['revision'],
        'paused': false,
      });
      await mobile({'op': 'pause', 'paused': true});
      expect(
        (await paused.timeout(const Duration(seconds: 5)))['paused'],
        true,
      );
      // A settings change can stop and immediately restart the same profile.
      // Do not wait for the old peer's network tasks to be dropped.
      for (var restart = 0; restart < 5; restart++) {
        await mobile({'op': 'stop'});
        final restored = await mobile(start) as Json;
        expect(restored['id'], self['id']);
        expect(restored['paused'], isTrue);
        expect(restored['trusted'][0]['id'], other['id']);
        expect(await mobile({'op': 'read'}), isNull);
      }
      await waitFor(() => mobile({'op': 'status'}), connected);
      final offline = mobile({
        'op': 'wait_for_change',
        'revision': null,
        'paused': true,
        'online': 1,
      });
      await remote({'op': 'stop'});
      expect(await daemon.exitCode, 0);
      final lost = await offline.timeout(const Duration(seconds: 5)) as Json;
      expect(connected(lost), isFalse);
      expect(lost['trusted'][0]['id'], other['id']);
    },
    skip: library == null || binary == null
        ? 'Set CLIPORT_FFI and CLIPORT_BIN to test compiled Rust targets'
        : false,
  );
}
