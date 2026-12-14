import 'package:material_ui/material_ui.dart';

const ink = Color(0xff173c39);
const teal = Color(0xff087769);
const muted = Color(0xff58716e);
const pale = Color(0xffe4f4ed);
const line = Color(0xffdce7e3);
const paper = Color(0xfff6f9f7);

ThemeData cliportTheme() {
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  return ThemeData(
    useMaterial3: true,
    scaffoldBackgroundColor: paper,
    colorScheme: ColorScheme.fromSeed(seedColor: teal).copyWith(
      primary: teal,
      surface: Colors.white,
      onSurface: ink,
      outline: line,
    ),
    fontFamilyFallback: const [
      'Noto Sans CJK SC',
      'PingFang SC',
      'Microsoft YaHei',
    ],
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: shape,
        minimumSize: const Size(76, 44),
        padding: const EdgeInsets.symmetric(horizontal: 18),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        side: const BorderSide(color: line),
        minimumSize: const Size(76, 44),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: paper,
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: line),
      ),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
    dividerTheme: const DividerThemeData(color: line, thickness: 1, space: 1),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: ink,
    ),
  );
}

IconData deviceIcon(String platform) {
  return switch (platform.toLowerCase()) {
    'ios' || 'android' => Icons.smartphone_rounded,
    'harmonyos next' || 'ohos' => Icons.tablet_mac_rounded,
    'macos' => Icons.laptop_mac_rounded,
    _ => Icons.desktop_windows_outlined,
  };
}

class Panel extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const Panel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(22),
  });
  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    width: double.infinity,
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: line),
    ),
    child: Material(type: MaterialType.transparency, child: child),
  );
}

class BannerArt extends CustomPainter {
  const BannerArt();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 240, size.height / 160);
    final brush = Paint()..isAntiAlias = true;
    void stroke(Color color, [double width = 2]) {
      brush
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = color
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
    }

    void fill(Color color) {
      brush
        ..style = PaintingStyle.fill
        ..color = color;
    }

    void rect(double x, double y, double w, double h, double r) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
        brush,
      );
    }

    const mint = Color(0xffa5efd3);
    const shade = Color(0xff125a53);
    const apricot = Color(0xffffbb71);
    stroke(const Color(0xff2d6963), 1);
    for (var i = 0; i < 3; i++) {
      canvas.drawCircle(const Offset(126, 82), 55 + i * 21.0, brush);
    }
    for (final dot in [
      const Offset(43, 35),
      const Offset(194, 18),
      const Offset(207, 118),
      const Offset(82, 145),
    ]) {
      fill(mint);
      canvas.drawCircle(dot, 2.6, brush);
    }
    fill(shade);
    rect(21, 46, 119, 74, 8);
    stroke(mint);
    rect(21, 46, 119, 74, 8);
    fill(const Color(0xff0b4643));
    rect(30, 55, 101, 55, 3);
    fill(mint);
    rect(12, 120, 137, 7, 4);
    stroke(mint);
    rect(64, 70, 29, 32, 4);
    fill(mint);
    rect(72, 66, 13, 7, 2);
    stroke(mint);
    canvas.drawLine(const Offset(71, 82), const Offset(86, 82), brush);
    canvas.drawLine(const Offset(71, 91), const Offset(81, 91), brush);
    fill(shade);
    rect(163, 35, 50, 90, 10);
    stroke(mint);
    rect(163, 35, 50, 90, 10);
    canvas.drawLine(const Offset(183, 42), const Offset(193, 42), brush);
    canvas.drawLine(const Offset(181, 118), const Offset(195, 118), brush);
    fill(apricot);
    canvas.drawCircle(const Offset(150, 81), 23, brush);
    stroke(ink, 2.7);
    canvas.drawPath(
      Path()
        ..moveTo(139, 76)
        ..lineTo(161, 76)
        ..lineTo(155, 70)
        ..moveTo(161, 86)
        ..lineTo(139, 86)
        ..lineTo(145, 92),
      brush,
    );
  }

  @override
  bool shouldRepaint(BannerArt oldDelegate) => false;
}
