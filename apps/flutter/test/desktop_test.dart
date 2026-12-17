import 'dart:io';
import 'package:cliport/desktop.dart';
import 'package:cliport/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final os in ['linux', 'macos']) {
    test(
      'login entry on $os is opt-in, escaped and removable in a temporary profile',
      () async {
        final root = await Directory.systemTemp.createTemp('cliport-login');
        addTearDown(() => root.delete(recursive: true));
        final start = LoginStartup(os, {
          'HOME': root.path,
          'XDG_CONFIG_HOME': '${root.path}/config',
        }, r'/tmp/Team & "Shared" 50% $HOME/Cliport');
        expect(await start.enabled(), isFalse);
        expect(await start.file.exists(), isFalse);
        await start.setEnabled(true);
        expect(await start.enabled(), isTrue);
        final text = await start.file.readAsString();
        expect(text, contains('--background'));
        if (os == 'linux') {
          expect(
            text,
            contains(
              r'Exec="/tmp/Team & \\"Shared\\" 50%% \\$HOME/Cliport" --background',
            ),
          );
        } else {
          expect(text, contains('Team &amp;'));
          expect(text, contains('CLIPORT_START_HIDDEN'));
        }
        await start.setEnabled(false);
        expect(await start.file.exists(), isFalse);
        await start.file.writeAsString('user-managed');
        await expectLater(start.setEnabled(true), throwsException);
        await expectLater(start.setEnabled(false), throwsException);
        expect(await start.file.readAsString(), 'user-managed');
      },
    );
  }

  test('Windows login command quotes the executable and needs no shell', () {
    final start = LoginStartup(
      'windows',
      {},
      r'C:\Program Files\Cliport\cliport.exe',
    );
    expect(start.entry, r'"C:\Program Files\Cliport\cliport.exe" --background');
  });

  test(
    'service status distinguishes consent, running state and system restrictions',
    () {
      expect(serviceDescription({}), contains('仅前台'));
      final starting = serviceDescription({
        'background': {'enabled': true, 'running': false, 'starting': true},
      });
      expect(starting, contains('正在启动'));
      expect(starting, isNot(contains('未运行')));
      expect(
        serviceDescription({
          'background': {'enabled': true, 'running': false},
        }),
        contains('未运行'),
      );
      final status = serviceDescription({
        'background': {
          'enabled': true,
          'running': true,
          'notifications': false,
          'restricted': true,
          'powerSave': true,
        },
      });
      for (final detail in ['运行中', '未允许显示通知', '限制', '省电']) {
        expect(status, contains(detail));
      }
      final state = {
        'background': {'enabled': true, 'running': true, 'applied': 'peer/2'},
        'revision': 'peer/2',
      };
      expect(serviceDescription(state), contains('已在后台写入'));
      state['revision'] = 'peer/3';
      expect(serviceDescription(state), isNot(contains('已在后台写入')));
      expect(
        serviceDescription({
          'background': {'enabled': false, 'running': true},
        }),
        contains('仅前台'),
      );
    },
  );
}
