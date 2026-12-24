import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/province.dart';

/// Blacks out the whole map except the [visible] provinces (the insurgent's
/// hideout and its neighbours). Drawn on both world copies. [progress]
/// (0..1) fades the black in or out.
class InsurgencyMaskPainter extends CustomPainter {
  final List<Province> visible;

  /// The hideout itself: drawn fully. Every other visible province is only
  /// half see-through ([neighborDim] of black over it).
  final Set<String> hostIds;
  final double wrapWidth;
  final Animation<double> progress;

  static const double neighborDim = 0.5;

  /// White laid over the hideout to make it brighter.
  static const double hostBrightness = 0.28;

  InsurgencyMaskPainter({
    required this.visible,
    required this.hostIds,
    required this.wrapWidth,
    required this.progress,
  }) : super(repaint: progress);

  @override
  void paint(Canvas canvas, Size size) {
    final t = progress.value;
    if (t <= 0) return;
    final copies = wrapWidth > 0 ? 2 : 1;
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size);
    for (var i = 0; i < copies; i++) {
      for (final p in visible) {
        path.addPath(p.path, Offset(i * wrapWidth, 0));
      }
    }
    final a = t.clamp(0.0, 1.0).toDouble();
    canvas.drawPath(
      path,
      Paint()
        ..isAntiAlias = true
        ..color = Color.fromRGBO(0, 0, 0, a),
    );

    // The bordering countries stay visible but faded.
    final dim = Paint()
      ..isAntiAlias = true
      ..color = Color.fromRGBO(0, 0, 0, a * neighborDim);
    for (var i = 0; i < copies; i++) {
      for (final p in visible) {
        if (hostIds.contains(p.id)) continue;
        canvas.drawPath(p.path.shift(Offset(i * wrapWidth, 0)), dim);
      }
    }

    // The hideout itself is lit up, so it stands out from its neighbours.
    final glow = Paint()
      ..isAntiAlias = true
      ..color = Color.fromRGBO(255, 255, 255, a * hostBrightness);
    for (var i = 0; i < copies; i++) {
      for (final p in visible) {
        if (!hostIds.contains(p.id)) continue;
        canvas.drawPath(p.path.shift(Offset(i * wrapWidth, 0)), glow);
      }
    }
  }

  @override
  bool shouldRepaint(InsurgencyMaskPainter old) =>
      old.visible != visible ||
      !setEquals(old.hostIds, hostIds) ||
      old.wrapWidth != wrapWidth;
}

/// Fine diagonal zebra stripes in the insurgent's color over every hideout.
/// [spread] sweeps the stripes over [spreadId] from its middle.
class InsurgencyStripePainter extends CustomPainter {
  final List<Province> hosts;
  final Color color;
  final double wrapWidth;
  final Animation<double> progress;
  final String? spreadId;
  final Animation<double> spread;

  InsurgencyStripePainter({
    required this.hosts,
    required this.color,
    required this.wrapWidth,
    required this.progress,
    required this.spreadId,
    required this.spread,
  }) : super(repaint: Listenable.merge([progress, spread]));

  @override
  void paint(Canvas canvas, Size size) {
    final t = progress.value.clamp(0.0, 1.0);
    if (hosts.isEmpty || t <= 0) return;

    // A repeating gradient gives soft, even stripes at any zoom (separate
    // thin lines come out jagged). The size is in map units.
    final period = (wrapWidth > 0 ? wrapWidth : size.width / 2) * 0.0032;
    final step = period / sqrt2;
    final clear = color.withAlpha(0);
    final paint = Paint()
      ..isAntiAlias = true
      ..color = Color.fromRGBO(0, 0, 0, 0.85 * t)
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(step, step),
        [color, color, clear, clear, color],
        const [0.0, 0.34, 0.5, 0.84, 1.0],
        TileMode.repeated,
      );

    for (var i = 0; i < (wrapWidth > 0 ? 2 : 1); i++) {
      for (final h in hosts) {
        canvas.save();
        canvas.translate(i * wrapWidth, 0);
        if (h.id == spreadId) {
          final r = (h.bounds.longestSide * 1.5) *
              Curves.easeInOut.transform(spread.value);
          canvas.clipPath(Path()
            ..addOval(Rect.fromCircle(center: h.anchor, radius: r)));
        }
        canvas.drawPath(h.path, paint);
        canvas.restore();
      }
    }
  }

  @override
  bool shouldRepaint(InsurgencyStripePainter old) =>
      !listEquals(old.hosts, hosts) ||
      old.color != color ||
      old.spreadId != spreadId ||
      old.wrapWidth != wrapWidth;
}
