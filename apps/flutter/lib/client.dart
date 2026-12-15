import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'bridge/api.dart' as native;
import 'bridge/frb_generated.dart';
import 'desktop.dart';

typedef Json = Map<String, dynamic>;

bool get desktop => Platform.isLinux || Platform.isWindows || Platform.isMacOS;

abstract interface class Client {
  Json get options;
  Future<void> start();
  Future<dynamic> command(Json message);
  Future<void> configure(Json options);
}

class NativeClient implements Client {
  static const sharing = MethodChannel('dev.sdutwsl.cliport/share');
  bool _loaded = false;
  late Directory _home;

  @override
  Json options = {
    'name': Platform.localHostname,
    'mdns': true,
    'history': false,
    'text_only': !desktop,
    'receive_files': false,
    'share_files': false,
    'foreground': false,
    'headless': false,
    'close_to_tray': true,
    'start_at_login': false,
    'auto_recover': true,
    'background': false,
    'background_text': false,
    'finish_sends': true,
  };

  File get prefs => File(path.join(_home.path, 'preferences.json'));

  String get binary {
    final bundled = path.join(
      path.dirname(Platform.resolvedExecutable),
      Platform.isWindows ? 'cliport-daemon.exe' : 'cliport-daemon',
    );
    return Platform.environment['CLIPORT_BIN'] ??
        (File(bundled).existsSync() ? bundled : 'cliport');
  }

  @override
  Future<void> start() async {
    _home = await getApplicationSupportDirectory();
    if (await prefs.exists()) {
      options.addAll(jsonDecode(await prefs.readAsString()) as Json);
    }
    if (desktop) {
      options['start_at_login'] = await LoginStartup.current().enabled();
    } else if (Platform.isAndroid) {
      final service = await _backgroundState();
      options['background'] = service['enabled'] == true;
    }
    await _launch();
    if (Platform.isAndroid && options['background'] == true) {
      try {
        await _background(requestPermission: false);
      } on PlatformException {
        // Keep foreground sync usable and surface the native service warning.
      }
    }
  }

  Future<Json> _backgroundState() async =>
      await sharing.invokeMapMethod<String, dynamic>('backgroundState') ?? {};

  Future<void> _background({required bool requestPermission}) =>
      sharing.invokeMethod<void>('setBackground', {
        'enabled': options['background'] == true,
        'requestPermission': requestPermission,
      });

  Future<void> _launch() async {
    if (!desktop) {
      if (!_loaded) {
        await RustLib.init(
          externalLibrary: Platform.isIOS
              ? ExternalLibrary.process(iKnowHowToUseIt: true)
              : null,
        );
        _loaded = true;
      }
      await command({
        'op': 'start',
        'config': {
          ...options,
          'dir': path.join(_home.path, 'profile'),
          'platform': Platform.isIOS ? 'iOS' : 'Android',
        },
      });
      return;
    }
    try {
      await command({'op': 'status'});
      return;
    } on Exception {
      // A detached daemon survives closing the window and can also be started by the CLI.
    }
    await Process.start(binary, [
      'daemon',
      if (options['auto_recover'] == true) '--supervise',
      '--name',
      options['name'] as String,
      if (options['mdns'] == false) '--no-mdns',
      if (options['history'] == true) '--history',
      if (options['headless'] == true) '--headless',
      if (options['text_only'] == true) '--text-only',
      if (options['receive_files'] == true && options['text_only'] != true)
        '--receive-files',
      if (options['share_files'] == true && options['text_only'] != true)
        '--share-files',
      if (options['relay'] != null) ...['--relay', options['relay'] as String],
    ], mode: ProcessStartMode.detached);
    for (var n = 0; n < 35; n++) {
      await Future<void>.delayed(const Duration(milliseconds: 160));
      try {
        await command({'op': 'status'});
        return;
      } on Exception {
        if (n == 34) rethrow;
      }
    }
  }

  @override
  Future<dynamic> command(Json message) async {
    final payload = jsonEncode(message);
    if (!desktop) {
      final extend =
          Platform.isIOS &&
          options['finish_sends'] == true &&
          const [
            'send',
            'send_html',
            'send_image',
            'send_file',
          ].contains(message['op']);
      final token = extend
          ? await sharing.invokeMethod<int>('beginSend')
          : null;
      try {
        final response =
            jsonDecode(await native.invoke(payload: payload)) as Json;
        if (response['error'] != null) throw Exception(response['error']);
        final value = response['result'];
        if (message['op'] == 'status' && Platform.isAndroid && value is Json) {
          final service = await _backgroundState();
          options['background'] = service['enabled'] == true;
          value['background'] = service;
        }
        return value;
      } finally {
        if (token != null) await sharing.invokeMethod<void>('endSend', token);
      }
    }
    final process = await Process.start(binary, ['rpc']);
    final stdout = process.stdout.transform(utf8.decoder).join();
    final stderr = process.stderr.transform(utf8.decoder).join();
    process.stdin.add(utf8.encode(payload));
    await process.stdin.close();
    if (await process.exitCode != 0) {
      throw Exception((await stderr).trim());
    }
    return jsonDecode(await stdout);
  }

  Future<void> _writePrefs(Json settings) async {
    final temp = File('${prefs.path}.tmp');
    await temp.writeAsString(jsonEncode(settings), flush: true);
    await temp.rename(prefs.path);
  }

  @override
  Future<void> configure(Json options) async {
    final previous = Json.of(this.options);
    final next = Json.of(options);
    if (Platform.isLinux && next['headless'] == true) next['text_only'] = true;
    if (next['text_only'] == true) {
      next['share_files'] = false;
      next['receive_files'] = false;
    }
    // Changing window, startup or service preferences should not interrupt
    // a live transfer or briefly disconnect a paired peer.
    const coreKeys = [
      'name',
      'mdns',
      'text_only',
      'history',
      'headless',
      'receive_files',
      'share_files',
      'relay',
      'auto_recover',
    ];
    final restart = coreKeys.any((key) => previous[key] != next[key]);
    final login =
        desktop && next['start_at_login'] != previous['start_at_login'];
    if (restart) {
      await command({'op': 'stop'});
      if (desktop) {
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    }
    this.options = next;
    try {
      if (restart) await _launch();
      await _writePrefs(next);
      if (login) {
        await LoginStartup.current().setEnabled(next['start_at_login'] == true);
      }
      if (Platform.isAndroid) {
        await _background(requestPermission: previous['background'] != true);
      }
    } catch (error) {
      this.options = previous;
      if (restart) {
        try {
          await command({'op': 'stop'});
          if (desktop) {
            await Future<void>.delayed(const Duration(milliseconds: 600));
          }
        } catch (_) {}
        await _launch();
      }
      await _writePrefs(previous);
      if (Platform.isAndroid) await _background(requestPermission: false);
      throw Exception('无法保存设置，已恢复原配置。$error');
    }
  }
}
