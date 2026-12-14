import 'package:cliport/client.dart';
import 'package:cliport/main.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

class Demo implements Client {
  @override
  Json options = {'name': '本机', 'mdns': true};
  final sent = <Json>[];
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
        'paused': sent.any((m) => m['op'] == 'pause'),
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
    sent.add(message);
    return {'delivered': 1};
  }
}

void main() {
  for (final size in [const Size(390, 844), const Size(1100, 760)]) {
    testWidgets('pairing and sending at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final client = Demo();
      await tester.pumpWidget(Cliport(client: client));
      await tester.pumpAndSettle();
      expect(find.text('023450'), findsOneWidget);
      final confirm = find.text('配对码一致');
      await tester.ensureVisible(confirm);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(client.sent.single['code'], '023450');
      await tester.tap(find.text('发送'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.tap(find.text('发送文本'));
      await tester.pumpAndSettle();
      expect(client.sent.last['text'], 'Hello');
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(find.text('同步设置'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
