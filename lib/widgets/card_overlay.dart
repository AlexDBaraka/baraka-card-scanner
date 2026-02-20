import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Draws a dark overlay with a transparent credit-card-shaped cutout in the
/// center, corner markers, and an optional scanning animation.
///
/// The card cutout uses the ISO 7810 aspect ratio (85.6 × 53.98 mm ≈ 1.586).
class CardOverlay extends StatelessWidget {
  final bool isScanning;
  final double numberProgress;
  final double expiryProgress;
  final double nameProgress;

  const CardOverlay({
    super.key,
    this.isScanning = false,
    this.numberProgress = 0,
    this.expiryProgress = 0,
    this.nameProgress = 0,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _CardOverlayPainter(
        isScanning: isScanning,
        numberProgress: numberProgress,
        expiryProgress: expiryProgress,
        nameProgress: nameProgress,
      ),
      child: const SizedBox.expand(),
    );
  }

  /// Returns the card-frame Rect for a given canvas size (used by the scanner
  /// screen to know where the guide is).
  static Rect cardRect(Size size) {
    final cardWidth = size.width * 0.88;
    final cardHeight = cardWidth / 1.586;
    final left = (size.width - cardWidth) / 2;
    final top = (size.height - cardHeight) / 2 - 40; // slightly above center
    return Rect.fromLTWH(left, top, cardWidth, cardHeight);
  }
}

class _CardOverlayPainter extends CustomPainter {
  final bool isScanning;
  final double numberProgress;
  final double expiryProgress;
  final double nameProgress;

  _CardOverlayPainter({
    required this.isScanning,
    required this.numberProgress,
    required this.expiryProgress,
    required this.nameProgress,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = CardOverlay.cardRect(size);
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(16));

    // --- Dark overlay with transparent cutout ---
    canvas.saveLayer(Offset.zero & size, Paint());
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = Colors.black.withValues(alpha: 0.65),
    );
    canvas.drawRRect(rrect, Paint()..blendMode = BlendMode.clear);
    canvas.restore();

    // --- Border ---
    final allDone =
        numberProgress >= 1.0 && expiryProgress >= 1.0 && nameProgress >= 1.0;
    final borderColor =
        allDone
            ? Colors.green
            : isScanning
                ? Colors.white
                : Colors.white70;

    canvas.drawRRect(
      rrect,
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );

    // --- Corner markers ---
    _drawCorners(canvas, rect, borderColor);

    // --- Scanning line animation hint ---
    if (isScanning && !allDone) {
      _drawScanHint(canvas, rect);
    }
  }

  void _drawCorners(Canvas canvas, Rect rect, Color color) {
    const len = 28.0;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.0
      ..strokeCap = StrokeCap.round;

    // Top-left
    canvas.drawLine(Offset(rect.left, rect.top + len), rect.topLeft, paint);
    canvas.drawLine(rect.topLeft, Offset(rect.left + len, rect.top), paint);
    // Top-right
    canvas.drawLine(
        Offset(rect.right - len, rect.top), rect.topRight, paint);
    canvas.drawLine(
        rect.topRight, Offset(rect.right, rect.top + len), paint);
    // Bottom-left
    canvas.drawLine(
        Offset(rect.left, rect.bottom - len), rect.bottomLeft, paint);
    canvas.drawLine(
        rect.bottomLeft, Offset(rect.left + len, rect.bottom), paint);
    // Bottom-right
    canvas.drawLine(
        Offset(rect.right - len, rect.bottom), rect.bottomRight, paint);
    canvas.drawLine(
        Offset(rect.right, rect.bottom - len), rect.bottomRight, paint);
  }

  void _drawScanHint(Canvas canvas, Rect rect) {
    // Subtle horizontal dashes showing the three zones:
    // card number zone (55% of card height), date zone (78%), name zone (88%).
    final dashPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.15)
      ..strokeWidth = 1.0;

    for (final fraction in [0.55, 0.78]) {
      final y = rect.top + rect.height * fraction;
      _drawDashedLine(
          canvas, Offset(rect.left + 12, y), Offset(rect.right - 12, y),
          dashPaint);
    }
  }

  void _drawDashedLine(
      Canvas canvas, Offset start, Offset end, Paint paint) {
    const dashWidth = 6.0;
    const gapWidth = 4.0;
    final totalDistance =
        math.sqrt(math.pow(end.dx - start.dx, 2) + math.pow(end.dy - start.dy, 2));
    final direction =
        Offset((end.dx - start.dx) / totalDistance, (end.dy - start.dy) / totalDistance);

    var current = 0.0;
    while (current < totalDistance) {
      final from = Offset(
          start.dx + direction.dx * current, start.dy + direction.dy * current);
      final to = Offset(
          start.dx + direction.dx * math.min(current + dashWidth, totalDistance),
          start.dy + direction.dy * math.min(current + dashWidth, totalDistance));
      canvas.drawLine(from, to, paint);
      current += dashWidth + gapWidth;
    }
  }

  @override
  bool shouldRepaint(_CardOverlayPainter old) =>
      isScanning != old.isScanning ||
      numberProgress != old.numberProgress ||
      expiryProgress != old.expiryProgress ||
      nameProgress != old.nameProgress;
}
