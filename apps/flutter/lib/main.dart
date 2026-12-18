import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitType;
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';
import 'package:tray_manager/tray_manager.dart';
import 'client.dart';
import 'desktop.dart';
import 'visual.dart';

part 'devices.dart';
part 'controls.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final background =
      args.contains('--background') ||
      Platform.environment['CLIPORT_START_HIDDEN'] == '1';
  if (desktop) {
    if (!await DesktopInstance.acquire(background: background)) exit(0);
    await windowManager.ensureInitialized();
    await windowManager.setPreventClose(true);
    await windowManager.setMinimumSize(const Size(430, 520));
    await windowManager.setTitle('Cliport');
  }
  runApp(Cliport(client: NativeClient(), background: background));
}

class Cliport extends StatelessWidget {
  final Client client;
  final bool background;
  const Cliport({super.key, required this.client, this.background = false});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Cliport',
    theme: cliportTheme(),
    home: Dashboard(client: client, background: background),
  );
}

class Dashboard extends StatefulWidget {
  final Client client;
  final bool background;
  const Dashboard({super.key, required this.client, this.background = false});
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard>
    with WidgetsBindingObserver, TrayListener, WindowListener {
  late final Client client = widget.client;
  final draft = TextEditingController();
  Json? state;
  String? problem;
  String? applied;
  String? pastedHtml;
  String? baseline;
  bool polling = false;
  bool active = true;
  bool ready = false;
  bool sending = false;
  bool tray = false;
  bool hidden = false;
  bool firstFrameDeferred = false;
  bool quitting = false;
  bool get nativeDesktop => desktop && client is NativeClient;
  StreamSubscription<void>? activations;
  Future<void>? connecting;
  int tab = 0;
  Timer? timer;
  List<Json> history = [];
  List<Json> inbox = [];
  bool get rich => state?['text_only'] == false;
  static const sections = ['设备', '发送', '设置'];
  static const icons = [
    Icons.devices_rounded,
    Icons.send_outlined,
    Icons.tune_rounded,
  ];
  bool get paused => state?['paused'] == true;
  List<Json> devices(String key) => (state?[key] as List? ?? []).cast<Json>();
  int get online => devices('trusted').where((p) => p['online'] == true).length;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (nativeDesktop) {
      if (widget.background && Platform.isLinux) {
        // GTK leaves the window unmapped at login. A Wayland compositor
        // cannot release buffers for it until the user opens the window.
        WidgetsBinding.instance.deferFirstFrame();
        firstFrameDeferred = true;
        hidden = true;
      }
      windowManager.addListener(this);
      activations = DesktopInstance.activations.listen((_) => showWindow());
      unawaited(setupTray());
    }
    unawaited(connect());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (nativeDesktop) windowManager.removeListener(this);
    activations?.cancel();
    if (tray) trayManager.removeListener(this);
    timer?.cancel();
    draft.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    active = lifecycle == AppLifecycleState.resumed;
    if (!active) {
      baseline = null;
      if (!desktop) timer?.cancel();
    } else if (ready) {
      if (!desktop) startPolling();
      unawaited(refresh());
    }
  }

  Future<void> setupTray() async {
    if (!nativeDesktop || tray) return;
    try {
      await trayManager.setIcon(
        Platform.isWindows ? 'assets/tray.ico' : 'assets/tray.png',
      );
      await trayManager.setContextMenu(
        Menu(
          items: [
            MenuItem(key: 'open', label: '显示 Cliport'),
            MenuItem(key: 'pause', label: '暂停 / 继续同步'),
            MenuItem.separator(),
            MenuItem(key: 'close', label: '隐藏到托盘'),
            MenuItem(key: 'quit', label: '停止同步并退出'),
          ],
        ),
      );
      if (!mounted || quitting) return;
      trayManager.addListener(this);
      setState(() => tray = true);
      if (widget.background && !Platform.isLinux) await hideWindow();
    } on Exception {
      // Without a tray, keep a taskbar entry so X cannot strand the user.
      if (widget.background) {
        await windowManager.show();
        resumeWindow();
        await windowManager.minimize();
      }
    }
  }

  @override
  void onWindowClose() {
    if (quitting) return;
    if (client.options['close_to_tray'] == false) {
      unawaited(quit());
    } else {
      unawaited(hideWindow());
    }
  }

  Future<void> hideWindow() async {
    if (quitting) return;
    if (!tray) return windowManager.minimize();
    hidden = true;
    timer?.cancel();
    await windowManager.hide();
  }

  void startPolling() {
    timer?.cancel();
    if (!ready || hidden || quitting || (!desktop && !active)) return;
    timer = Timer.periodic(
      Duration(milliseconds: desktop ? 1800 : 1000),
      (_) => refresh(),
    );
  }

  void resumeWindow() {
    if (!hidden || quitting) return;
    hidden = false;
    if (firstFrameDeferred) {
      firstFrameDeferred = false;
      WidgetsBinding.instance.allowFirstFrame();
    }
    startPolling();
    unawaited(refresh());
  }

  @override
  void onWindowFocus() => resumeWindow();

  Future<void> showWindow() async {
    if (quitting) return;
    await windowManager.show();
    if (await windowManager.isMinimized()) await windowManager.restore();
    await windowManager.focus();
    resumeWindow();
  }

  @override
  void onTrayIconMouseDown() => unawaited(showWindow());

  Future<void> quit() async {
    if (quitting || !nativeDesktop) return;
    quitting = true;
    timer?.cancel();
    // The tray can become usable before the detached daemon publishes its
    // control socket. Stop that same daemon even on an immediate quit.
    await connecting;
    try {
      await client.command({'op': 'stop'});
    } catch (e) {
      if (ready && problem == null) {
        quitting = false;
        await showWindow();
        startPolling();
        await refresh();
        notice('无法停止同步服务。$e');
        return;
      }
    }
    if (tray) await trayManager.destroy();
    await DesktopInstance.release();
    if (Platform.isLinux) {
      // Ask Flutter to detach the GTK windows and quit the application.
      // Closing the implicit view directly can race a pending render frame.
      await ServicesBinding.instance.exitApplication(AppExitType.required);
      return;
    }
    await windowManager.setPreventClose(false);
    await windowManager.destroy();
  }

  @override
  void onTrayIconRightMouseDown() async {
    await trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem item) async {
    switch (item.key) {
      case 'open':
        onTrayIconMouseDown();
      case 'pause':
        try {
          final current = await client.command({'op': 'status'}) as Json;
          await client.command({
            'op': 'pause',
            'paused': current['paused'] != true,
          });
          await refresh();
        } catch (e) {
          await showWindow();
          notice(e.toString());
        }
      case 'close':
        await hideWindow();
      case 'quit':
        await quit();
    }
  }

  Future<void> connect([Json? options]) {
    if (quitting) return Future<void>.value();
    return connecting ??= configureClient(
      options,
    ).whenComplete(() => connecting = null);
  }

  Future<void> configureClient(Json? options) async {
    timer?.cancel();
    ready = false;
    if (mounted) setState(() => problem = null);
    try {
      if (options == null) {
        await client.start();
      } else {
        await client.configure(options);
      }
      if (!mounted || quitting) return;
      ready = true;
      baseline = null;
      if (options == null) applied = null;
      await refresh();
      if (!mounted) return;
      startPolling();
    } catch (e) {
      if (mounted) setState(() => problem = e.toString());
    }
  }

  Future<void> refresh() async {
    if (polling || !ready || (!desktop && !active)) return;
    polling = true;
    try {
      final next = await client.command({'op': 'status'}) as Json;
      if (!mounted) return;
      final changed = state?['received'] != next['received'];
      setState(() {
        state = next;
        problem = null;
      });
      if (changed && tab == 1 && next['receive_files'] == true) {
        await loadInbox();
      }
      if (!desktop && active) await mobileClipboard(next);
    } catch (e) {
      if (mounted) setState(() => problem = e.toString());
    } finally {
      polling = false;
    }
  }

  Future<void> mobileClipboard(Json current) async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final shared = await NativeClient.sharing.invokeMethod<String>(
          'takeText',
        );
        if (shared != null && shared.isNotEmpty && mounted) {
          pastedHtml = null;
          draft.text = shared;
          setState(() => tab = 1);
        }
      } on MissingPluginException {
        // An unsigned iOS build can omit the optional share extension.
      } on PlatformException catch (e) {
        if (e.code != 'inactive') rethrow;
        baseline = null;
        return;
      }
    }
    if (paused || !active) {
      baseline = null;
      if (paused) applied = current['revision'] as String?;
      return;
    }
    final revision = current['revision'] as String?;
    if (Platform.isAndroid &&
        revision != null &&
        current['background']?['applied'] == revision &&
        applied != revision) {
      // The service already wrote this revision. A user may have copied
      // something unrelated since then, so never write it twice on resume.
      applied = revision;
      baseline = null;
    }
    if (revision != null &&
        revision != applied &&
        !revision.startsWith("${current['id']}/")) {
      final clip = await client.command({'op': 'read'}) as Json?;
      if (clip == null || !active || clip['origin'] == current['id']) return;
      final event = "${clip['origin']}/${clip['clock']}";
      try {
        if (clip['file'] != null) {
          notice('文件已保存到本机收件箱');
        } else if (clip['mime'] == 'image/png' && rich) {
          final image =
              await client.command({'op': 'read_image', 'revision': event})
                  as String;
          if (!active || paused) return;
          baseline = null;
          await NativeClient.sharing.invokeMethod<void>(
            'writePng',
            base64Decode(image),
          );
        } else if (clip['text'] is String && !paused) {
          baseline = clip['text'] as String;
          if (rich && clip['html'] != null) {
            await NativeClient.sharing.invokeMethod<void>('writeHtml', {
              'text': baseline,
              'html': clip['html'],
            });
          } else {
            await NativeClient.sharing.invokeMethod<void>(
              'writeText',
              baseline!,
            );
          }
        }
        applied = event;
      } catch (e) {
        if (e is PlatformException && e.code == 'inactive') {
          baseline = null;
          return;
        }
        // A missing platform format should not disconnect the device dashboard.
        if (mounted) notice('无法写入剪贴板。$e');
        applied = event;
      }
      return;
    }
    if (Platform.isAndroid && client.options['foreground'] == true && active) {
      if (online == 0) {
        baseline = null;
        return;
      }
      final item = await NativeClient.sharing.invokeMapMethod<String, String>(
        'readSafeText',
      );
      // Loss of focus or an OS-marked secret invalidates the baseline. Never
      // send the first clipboard snapshot after access becomes available again.
      final text = item?['text'];
      if (text == null || !active || paused) {
        baseline = null;
        return;
      }
      final changed = baseline != null && baseline != text;
      baseline = text;
      if (changed && text.isNotEmpty) {
        try {
          final html = rich ? (item?['html']) : null;
          await client.command({
            'op': html == null ? 'send' : 'send_html',
            'text': text,
            'html': ?html,
          });
        } on Exception catch (e) {
          notice(e.toString());
        }
      }
    }
  }

  void update(VoidCallback callback) => setState(callback);
  void notice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<dynamic> act(Json cmd) async {
    try {
      final result = await client.command(cmd);
      await refresh();
      return result;
    } catch (e) {
      notice(e.toString());
      return null;
    }
  }

  void go(int index) {
    setState(() => tab = index);
    if (index == 1 && state?['history'] == true) unawaited(loadHistory());
    if (index == 1 && state?['receive_files'] == true) unawaited(loadInbox());
  }

  Future<void> loadHistory() async {
    final data = await act({'op': 'history'});
    if (data is List && mounted) setState(() => history = data.cast<Json>());
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 790;
    final page = problem != null
        ? errorPage()
        : state == null
        ? const Center(child: CircularProgressIndicator())
        : switch (tab) {
            0 => devicesPage(),
            1 => sendPage(),
            _ => Settings(
              key: ValueKey(state!['id']),
              client: client,
              state: state!,
              tray: tray,
              onQuit: nativeDesktop ? quit : null,
              onSave: (options) async {
                setState(() {
                  state = null;
                  history = [];
                  inbox = [];
                  tab = 0;
                });
                await connect(options);
                if (problem == null && mounted) notice('设置已保存');
              },
              onClear: () async {
                if (await act({'op': 'clear_history'}) != null) {
                  history = [];
                  notice('本机历史已清除');
                }
              },
            ),
          };
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            if (wide) sidebar(),
            Expanded(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1060),
                  child: page,
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              backgroundColor: Colors.white,
              indicatorColor: pale,
              selectedIndex: tab,
              onDestinationSelected: go,
              destinations: [
                for (var i = 0; i < 3; i++)
                  NavigationDestination(
                    icon: Icon(icons[i]),
                    label: sections[i],
                  ),
              ],
            ),
    );
  }

  Widget sidebar() => Container(
    width: 210,
    padding: const EdgeInsets.fromLTRB(17, 32, 17, 24),
    decoration: const BoxDecoration(
      color: Colors.white,
      border: Border(right: BorderSide(color: line)),
    ),
    child: Material(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Row(
              children: [
                Image.asset('assets/mark.png', width: 36),
                const SizedBox(width: 10),
                const Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      'Cliport',
                      style: TextStyle(
                        fontSize: 23,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -.8,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 46),
          for (var i = 0; i < sections.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Material(
                color: i == tab ? pale : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                child: ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  onTap: () => go(i),
                  leading: Icon(icons[i], color: i == tab ? teal : muted),
                  title: Text(
                    sections[i],
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: i == tab ? FontWeight.w700 : FontWeight.w500,
                      color: i == tab ? teal : muted,
                    ),
                  ),
                ),
              ),
            ),
          const Spacer(),
          const Divider(),
          const SizedBox(height: 16),
          if (state != null)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              onTap: identity,
              leading: Icon(deviceIcon(state!['platform']), color: muted),
              title: Text(
                state!['name'],
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
              subtitle: const Text(
                '本机信息',
                style: TextStyle(color: muted, fontSize: 12),
              ),
              trailing: const Icon(Icons.chevron_right, size: 17),
            ),
        ],
      ),
    ),
  );

  Widget errorPage() => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Panel(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.sync_problem_rounded, color: teal, size: 46),
            const SizedBox(height: 16),
            const Text(
              '无法连接同步服务',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            SelectableText(problem!, style: const TextStyle(color: muted)),
            const SizedBox(height: 20),
            FilledButton(onPressed: () => connect(), child: const Text('重新连接')),
          ],
        ),
      ),
    ),
  );
}
