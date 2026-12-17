import 'package:cliport/client.dart';
import 'package:cliport/main.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

class Demo implements Client {
  @override
  Json options = {'name': '本机', 'mdns': true};
  final sent = <Json>[];
  bool paused = false;
  @override
  Future<void> start() async {}
  @override
  Future<void> configure(Json options) async {
    this.options = options;
  }

  @override
  Future<dynamic> command(Json message) async {
    if (message['op'] == 'status') {
      return {
        'name': options['name'],
        'platform': 'linux',
        'id': 'a' * 64,
        'addresses': ['192.168.0.1:2345'],
        'port': 2345,
        'mdns': true,
        'sent': 2,
        'received': 7,
        'paused': paused,
        'pending': [
          {
            'name': 'Tablet',
            'id': 'b' * 64,
            'code': '023450',
            'approved': false,
          },
        ],
        'trusted': [
          {
            'name': '书房电脑',
            'platform': 'windows',
            'id': 'c' * 64,
            'online': true,
          },
        ],
        'discovered': [
          {
            'name': 'HarmonyOS PC',
            'platform': 'HarmonyOS NEXT',
            'id': 'd' * 64,
          },
        ],
      };
    }
    if (message['op'] == 'pause') paused = message['paused'] as bool;
    sent.add(message);
    return {'delivered': 1};
  }
}

void main() {
  for (final size in [
    const Size(320, 640),
    const Size(390, 844),
    const Size(780, 640),
    const Size(800, 900),
    const Size(1100, 760),
  ]) {
    testWidgets('pairing and sending at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final client = Demo();
      await tester.pumpWidget(Cliport(client: client));
      await tester.pumpAndSettle();
      expect(find.text('023450'), findsOneWidget);
      await tester.ensureVisible(find.text('023450'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('配对码 023450'), findsOneWidget);
      final confirm = find.text('配对码一致');
      await tester.ensureVisible(confirm);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(client.sent.single['code'], '023450');
      await tester.tap(find.text('发送'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.ensureVisible(find.text('发送文本'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('发送文本'));
      await tester.pumpAndSettle();
      expect(client.sent.last['text'], 'Hello');
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(find.text('同步设置'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('background options are saved only after an explicit action', (
    tester,
  ) async {
    final client = Demo();
    client.options['close_to_tray'] = true;
    client.options['start_at_login'] = false;
    await tester.pumpWidget(Cliport(client: client));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('后台运行'), findsOneWidget);
    await tester.tap(find.text('点 × 隐藏到托盘'));
    await tester.tap(find.text('登录时自动启动'));
    await tester.pumpAndSettle();
    expect(client.options['start_at_login'], isFalse);
    expect(client.options['close_to_tray'], isTrue);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(client.options['start_at_login'], isTrue);
    expect(client.options['close_to_tray'], isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'saving settings respects a background stop from the notification',
    (tester) async {
      final client = Demo();
      client.options['background'] = true;
      Widget page(bool enabled) => MaterialApp(
        home: Scaffold(
          body: Settings(
            client: client,
            state: {
              'background': {'enabled': enabled},
            },
            tray: false,
            onSave: client.configure,
            onClear: () async {},
          ),
        ),
      );
      await tester.pumpWidget(page(true));
      await tester.pumpAndSettle();
      await tester.pumpWidget(page(false));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(client.options['background'], isFalse);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('pause blocks sends and resuming preserves the draft', (
    tester,
  ) async {
    final client = Demo();
    await tester.pumpWidget(Cliport(client: client));
    await tester.pumpAndSettle();
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('暂停同步');
    expect(client.paused, isTrue);
    await tap('发送');
    await tester.enterText(find.byType(TextField), 'safe to send after resume');
    await tap('发送文本');
    expect(client.sent.where((m) => m['op'] == 'send'), isEmpty);
    await tap('设备');
    await tap('继续同步');
    expect(client.paused, isFalse);
    await tap('发送');
    expect(find.text('safe to send after resume'), findsOneWidget);
    await tap('发送文本');
    expect(client.sent.last['text'], 'safe to send after resume');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('trust is revoked only after a deliberate choice', (
    tester,
  ) async {
    final client = Demo();
    await tester.pumpWidget(Cliport(client: client));
    await tester.pumpAndSettle();
    final details = find.byTooltip('设备详情');
    await tester.dragUntilVisible(
      details,
      find.byType(ListView).first,
      const Offset(0, -220),
    );
    await tester.pumpAndSettle();
    await tester.tap(details);
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(client.sent, isEmpty);
    await tester.tap(details);
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销信任'));
    await tester.pumpAndSettle();
    expect(client.sent.single, {'op': 'revoke', 'id': 'c' * 64});
    await tester.pumpWidget(const SizedBox());
  });
}
