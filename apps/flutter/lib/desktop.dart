import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

/// One tray per profile. The lock belongs to the process, so even a hard crash
/// leaves the next launch free to acquire it. A second launch only requests
/// activation and cannot send any commands to the daemon.
class DesktopInstance {
  static RandomAccessFile? _lock;
  static StreamSubscription<FileSystemEvent>? _watcher;
  static final _show = StreamController<void>();
  static Stream<void> get activations => _show.stream;

  static Future<bool> acquire({required bool background}) async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    final signal = File(path.join(dir.path, 'show-window'));
    final lock = await File(
      path.join(dir.path, 'window.lock'),
    ).open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.exclusive);
    } on FileSystemException catch (e) {
      await lock.close();
      // EAGAIN/EACCES on Unix, ERROR_LOCK_VIOLATION on Windows.
      if (!(Platform.isWindows ? [33] : [11, 13, 35]).contains(
        e.osError?.errorCode,
      )) {
        rethrow;
      }
      if (!background) await signal.writeAsString('show', flush: true);
      return false;
    }
    _lock = lock;
    Future<void> consume() async {
      try {
        await signal.delete();
        _show.add(null);
      } on PathNotFoundException {
        // Create and modify events can refer to the same launch.
      } on FileSystemException {
        // A Windows writer can still have the signal open.
        if (await signal.exists()) _show.add(null);
      }
    }

    _watcher = dir
        .watch(events: FileSystemEvent.create | FileSystemEvent.modify)
        .where((event) => path.basename(event.path) == 'show-window')
        .listen((_) => unawaited(consume()));
    if (await signal.exists()) await consume();
    return true;
  }

  static Future<void> release() async {
    await _watcher?.cancel();
    await _lock?.close();
    _lock = null;
  }
}

/// User-scoped login entries. Only call setEnabled after a user saves a change.
class LoginStartup {
  LoginStartup(this.os, this.env, this.executable);
  factory LoginStartup.current() => LoginStartup(
    Platform.operatingSystem,
    Platform.environment,
    Platform.environment['CLIPORT_UI'] ?? Platform.resolvedExecutable,
  );
  final String os;
  final Map<String, String> env;
  final String executable;
  static const _id = 'dev.sdutwsl.cliport';
  static const _key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';

  File get file => File(
    os == 'macos'
        ? path.join(env['HOME']!, 'Library', 'LaunchAgents', '$_id.plist')
        : path.join(
            env['XDG_CONFIG_HOME'] ?? path.join(env['HOME']!, '.config'),
            'autostart',
            '$_id.desktop',
          ),
  );

  String get entry {
    if (RegExp(r'[\x00-\x1f]').hasMatch(executable)) {
      throw const FormatException('启动路径包含控制字符');
    }
    if (os == 'windows') return '"$executable" --background';
    if (os == 'macos') {
      final xml = const HtmlEscape(HtmlEscapeMode.element).convert(executable);
      return '''<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>$_id</string>
<key>ProgramArguments</key><array><string>$xml</string><string>--background</string></array>
<key>EnvironmentVariables</key><dict><key>CLIPORT_START_HIDDEN</key><string>1</string></dict>
<key>RunAtLoad</key><true/>
</dict></plist>
''';
    }
    // Exec is unescaped first as a desktop entry string, then as an argument.
    final quoted = executable
        .replaceAllMapped(RegExp(r'["`$\\]'), (m) => '\\${m[0]}')
        .replaceAll('\\', '\\\\')
        .replaceAll('%', '%%');
    return '''[Desktop Entry]
Type=Application
Name=Cliport
Exec="$quoted" --background
Terminal=false
X-Cliport-Managed=true
''';
  }

  Future<ProcessResult> _registry(List<String> args) => Process.run(
    path.join(env['SystemRoot']!, 'System32', 'reg.exe'),
    args,
    stdoutEncoding: systemEncoding,
    stderrEncoding: systemEncoding,
  );

  Future<bool> enabled() async {
    if (os == 'windows') {
      final result = await _registry(['query', _key, '/v', _id]);
      return result.exitCode == 0 &&
          result.stdout.toString().contains('--background');
    }
    if (!await file.exists()) return false;
    final content = await file.readAsString();
    return os == 'macos'
        ? content.contains('<key>Label</key><string>$_id</string>')
        : content.contains('X-Cliport-Managed=true') &&
              !content.contains('Hidden=true');
  }

  Future<void> setEnabled(bool enable) async {
    if (os == 'windows') {
      final result = await _registry([
        enable ? 'add' : 'delete',
        _key,
        '/v',
        _id,
        if (enable) ...['/t', 'REG_SZ', '/d', entry],
        '/f',
      ]);
      if (result.exitCode != 0) throw Exception('无法更新当前用户的登录启动项');
      return;
    }
    if (await file.exists() && !await enabled()) {
      throw Exception('已有自定义启动项，请检查 ${file.path}');
    }
    if (enable) {
      await file.parent.create(recursive: true);
      final temp = await File('${file.path}.$pid.tmp').create(exclusive: true);
      try {
        await temp.writeAsString(entry, flush: true);
        await temp.rename(file.path);
      } finally {
        if (await temp.exists()) await temp.delete();
      }
    } else if (await file.exists()) {
      await file.delete();
    }
  }
}
