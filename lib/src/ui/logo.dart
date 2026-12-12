import 'package:material_ui/material_ui.dart';

import '../app/theme.dart';

/// The Duo logo, drawn in code so the app needs no image assets. It mirrors
/// `docs/images/logo.svg` (512 × 512 units): a message bubble and a file
/// bubble on a teal tile.
class DuoLogo extends StatelessWidget {
  const DuoLogo({super.key, this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: _LogoPainter()),
    );
  }
}

class _LogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 512, size.height / 512);
    const tile = Rect.fromLTWH(0, 0, 512, 512);
    final background = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [DuoColors.tealLight, DuoColors.teal],
      ).createShader(tile);
    canvas.drawRRect(RRect.fromRectAndRadius(tile, const Radius.circular(112)), background);

    // Message bubble (white) with two lines of text.
    final message = Path()
      ..moveTo(140, 104)
      ..lineTo(316, 104)
      ..arcToPoint(const Offset(360, 148), radius: const Radius.circular(44))
      ..lineTo(360, 248)
      ..arcToPoint(const Offset(316, 292), radius: const Radius.circular(44))
      ..lineTo(196, 292)
      ..lineTo(140, 340)
      ..lineTo(140, 292)
      ..arcToPoint(const Offset(96, 248), radius: const Radius.circular(44))
      ..lineTo(96, 148)
      ..arcToPoint(const Offset(140, 104), radius: const Radius.circular(44))
      ..close();
    canvas.drawPath(message, Paint()..color = Colors.white);
    final ink = Paint()..color = DuoColors.teal;
    canvas.drawRRect(RRect.fromLTRBR(136, 158, 286, 182, const Radius.circular(12)), ink);
    canvas.drawRRect(RRect.fromLTRBR(136, 206, 232, 230, const Radius.circular(12)), ink);

    // File bubble (amber), separated from the message bubble by a gap.
    final file = Path()
      ..moveTo(228, 236)
      ..lineTo(376, 236)
      ..arcToPoint(const Offset(416, 276), radius: const Radius.circular(40))
      ..lineTo(416, 344)
      ..arcToPoint(const Offset(376, 384), radius: const Radius.circular(40))
      ..lineTo(370, 384)
      ..lineTo(370, 424)
      ..lineTo(322, 384)
      ..lineTo(228, 384)
      ..arcToPoint(const Offset(188, 344), radius: const Radius.circular(40))
      ..lineTo(188, 276)
      ..arcToPoint(const Offset(228, 236), radius: const Radius.circular(40))
      ..close();
    canvas.drawPath(
      file,
      Paint()
        ..shader = background.shader
        ..style = PaintingStyle.stroke
        ..strokeWidth = 20
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(file, Paint()..color = DuoColors.amber);

    // A sheet of paper with a folded corner.
    final page = Path()
      ..moveTo(273, 264)
      ..lineTo(309, 264)
      ..lineTo(339, 294)
      ..lineTo(339, 348)
      ..arcToPoint(const Offset(331, 356), radius: const Radius.circular(8))
      ..lineTo(273, 356)
      ..arcToPoint(const Offset(265, 348), radius: const Radius.circular(8))
      ..lineTo(265, 272)
      ..arcToPoint(const Offset(273, 264), radius: const Radius.circular(8))
      ..close();
    canvas.drawPath(page, Paint()..color = Colors.white);
    final fold = Path()
      ..moveTo(309, 264)
      ..lineTo(309, 286)
      ..arcToPoint(const Offset(317, 294), radius: const Radius.circular(8), clockwise: false)
      ..lineTo(339, 294)
      ..close();
    canvas.drawPath(fold, Paint()..color = DuoColors.amberDark);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
