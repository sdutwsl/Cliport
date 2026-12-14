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
    await _launch();
  }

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
      final response =
          jsonDecode(await native.invoke(payload: payload)) as Json;
      if (response['error'] != null) throw Exception(response['error']);
      return response['result'];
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

  @override
  Future<void> configure(Json options) async {
    final previous = this.options;
    final next = Json.of(options);
    if (Platform.isLinux && next['headless'] == true) next['text_only'] = true;
    if (next['text_only'] == true) {
      next['share_files'] = false;
      next['receive_files'] = false;
    }
    await command({'op': 'stop'});
    await Future<void>.delayed(const Duration(milliseconds: 600));
    this.options = next;
    try {
      await _launch();
      final temp = File('${prefs.path}.tmp');
      await temp.writeAsString(jsonEncode(next), flush: true);
      await temp.rename(prefs.path);
    } catch (error) {
      // Keep the last working configuration available for the next launch.
      try {
        await command({'op': 'stop'});
      } catch (_) {}
      this.options = previous;
      throw Exception('设置未保存，请重试以恢复原配置。$error');
    }
  }
}
