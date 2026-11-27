import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';

/// Cyan for the held-tickets border on dark surfaces. An owner-approved
/// exception to the brand palette; used for nothing else.
const kTronCyanDark = Color(0xFF00E5FF);

/// Cyan for light surfaces. `#00E5FF` is only 1.1-1.4:1 there; this one is
/// 3.3:1 or more against every light surface (4.2:1 on the page colour).
const kTronCyanLight = Color(0xFF00838F);

/// The border cyan for [brightness].
Color tronCyanFor(Brightness brightness) =>
    brightness == Brightness.dark ? kTronCyanDark : kTronCyanLight;

// ─── Tron light-trail border ─────────────────────────────────────────────────
//
// A "neon comet" animation that races around a rounded-rect border.
// Use [TronBorderPainter] inside a [CustomPaint] driven by an
// [AnimationController] that repeats (0 → 1 → 0 → …).
//
// Typical usage:
//
//   Positioned.fill(
//     child: AnimatedBuilder(
//       animation: _ctrl,
//       builder: (_, __) => CustomPaint(
//         painter: TronBorderPainter(_ctrl.value, radius: 12),
//       ),
//     ),
//   )
//
// where [_ctrl] is an AnimationController with `.repeat()`.

/// Extracts a [Path] segment from [metric] between [from] and [to], handling
/// wrap-around when the segment crosses the end of the perimeter.
Path extractWrappedPath(PathMetric metric, double from, double to) {
  final len = metric.length;
  final f = from % len;
  final e = to % len;
  if (f <= e) return metric.extractPath(f, e);
  // Segment wraps around the end of the perimeter.
  final p = metric.extractPath(f, len);
  p.addPath(metric.extractPath(0, e), Offset.zero);
  return p;
}

/// Paints a glowing cyan comet chasing around a rounded-rect border.
///
/// [t] is the animation progress (0.0 → 1.0), typically from
/// [AnimationController.value] driven with [AnimationController.repeat].
/// [radius] should match the border-radius of the widget being decorated.
/// [color] defaults to [kTronCyanDark] (`#00E5FF`).
///
/// With [staticBorder] (reduced motion) only a steady outline is drawn: no
/// comet, no glow, nothing that moves.
class TronBorderPainter extends CustomPainter {
  const TronBorderPainter(
    this.t, {
    this.radius = 12.0,
    this.color = kTronCyanDark,
    this.staticBorder = false,
  });

  /// Draw a plain steady outline instead of the comet.
  final bool staticBorder;

  /// Animation progress, 0.0 → 1.0.
  final double t;

  /// Corner radius — should match the decorated widget's border-radius.
  final double radius;

  /// Comet colour. Defaults to cyan ([kTronCyanDark]).
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Rect.fromLTWH(1, 1, size.width - 2, size.height - 2),
      Radius.circular(radius),
    );

    // 1 ── Faint static base border
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = color.withValues(alpha: 0.18),
    );

    if (staticBorder) {
      canvas.drawRRect(
        rrect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..color = color.withValues(alpha: 0.85),
      );
      return;
    }

    final path = Path()..addRRect(rrect);
    final metric = path.computeMetrics().first;
    final len = metric.length;
    final head = t * len;
    final trail = len * 0.30; // 30 % of perimeter

    // 2 ── Trail: 8 steps ramping from dim → bright
    const steps = 8;
    for (var i = 0; i < steps; i++) {
      final alpha = ((i + 1) / steps) * 0.65;
      final from = head - trail * (steps - i) / steps;
      final to = head - trail * (steps - i - 1) / steps;
      canvas.drawPath(
        extractWrappedPath(metric, from, to),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..strokeCap = StrokeCap.round
          ..color = color.withValues(alpha: alpha),
      );
    }

    // 3 ── Soft glow bloom on the front half of the trail
    canvas.drawPath(
      extractWrappedPath(metric, head - trail * 0.5, head),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5
        ..strokeCap = StrokeCap.round
        ..color = color.withValues(alpha: 0.30)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );

    // 4 ── Bright white tip with halo
    final tipLen = math.min(16.0, trail * 0.12);
    canvas.drawPath(
      extractWrappedPath(metric, head - tipLen, head),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: 0.90)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
  }

  @override
  bool shouldRepaint(TronBorderPainter old) =>
      old.t != t ||
      old.color != color ||
      old.staticBorder != staticBorder ||
      old.radius != radius;
}
