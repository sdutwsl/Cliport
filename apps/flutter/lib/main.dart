import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';
import 'package:tray_manager/tray_manager.dart';
import 'client.dart';
import 'visual.dart';

part 'devices.dart';
part 'controls.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (desktop) {
    await windowManager.ensureInitialized();
    await windowManager.setMinimumSize(const Size(430, 520));
    await windowManager.setTitle('Cliport');
  }
  runApp(Cliport(client: NativeClient()));
}

class Cliport extends StatelessWidget {
  final Client client;
  const Cliport({super.key, required this.client});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Cliport',
    theme: cliportTheme(),
    home: Dashboard(client: client),
  );
}

class Dashboard extends StatefulWidget {
  final Client client;
  const Dashboard({super.key, required this.client});
  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard>
    with WidgetsBindingObserver, TrayListener {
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
    unawaited(connect());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (tray) trayManager.removeListener(this);
    timer?.cancel();
    draft.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    active = lifecycle == AppLifecycleState.resumed;
    if (!active) baseline = null;
    if (active && ready) unawaited(refresh());
  }

  Future<void> setupTray() async {
    if (!desktop || tray || client is! NativeClient) return;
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
            MenuItem(key: 'close', label: '关闭窗口，保留同步'),
            MenuItem(key: 'quit', label: '停止同步并退出'),
          ],
        ),
      );
      trayManager.addListener(this);
      tray = true;
    } on Exception {
      // Window controls remain available when the desktop does not expose a tray.
    }
  }

  @override
  void onTrayIconMouseDown() async {
    await windowManager.show();
    await windowManager.focus();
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
        await act({'op': 'pause', 'paused': !paused});
      case 'close':
        await windowManager.hide();
      case 'quit':
        timer?.cancel();
        await client.command({'op': 'stop'});
        await trayManager.destroy();
        await windowManager.destroy();
    }
  }

  Future<void> connect([Json? options]) async {
    timer?.cancel();
    ready = false;
    if (mounted) setState(() => problem = null);
    try {
      if (options == null) {
        await client.start();
      } else {
        await client.configure(options);
      }
      if (!mounted) return;
      ready = true;
      baseline = null;
      applied = null;
      await refresh();
      if (!mounted) return;
      timer = Timer.periodic(
        Duration(milliseconds: desktop ? 1800 : 1000),
        (_) => refresh(),
      );
      await setupTray();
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
              onSave: (options) async {
                setState(() {
                  state = null;
                  history = [];
                  inbox = [];
                  tab = 0;
                });
                await connect(options);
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
