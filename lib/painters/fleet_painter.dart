import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../config/game_rules.dart';
import '../models/province_state.dart';
import '../services/server_clock.dart';
import '../services/sonar_beam.dart';
import '../theme/conquera_theme.dart';
import 'map_painter.dart';

/// One fleet's trip along [route] (points at sea, base end first). The dashed
/// line runs from the territory centre [from], along the route, to [to].
@immutable
class FleetVoyage {
  final Fleet fleet;
  final List<Offset> route;
  final Offset from;
  final Offset to;
  final Color color;
  final bool showRoute;

  /// Navy aboard; null when hidden from this player.
  final int? navy;

  /// Radar circles (centre, radius in map units) that must cover the ship for
  /// it to be drawn. Null = always drawn.
  final List<(Offset, double)>? radars;

  /// Directional radar beams, which show a ship like the circles do.
  final List<RadarCone> cones;

  /// This player's sonar beams: a ship lit by one is drawn with its power.
  final List<SonarBeam> sonars;

  /// True for this player's own fleet, whose power always shows.
  final bool mine;

  const FleetVoyage({
    required this.fleet,
    required this.route,
    required this.from,
    required this.to,
    required this.color,
    required this.showRoute,
    this.navy,
    this.radars,
    this.cones = const [],
    this.sonars = const [],
    this.mine = false,
  });

  /// True if a ship at [position] is drawn on a map [wrapWidth] wide.
  bool visibleAt(Offset position, double wrapWidth) {
    final circles = radars;
    return circles == null ||
        _inside(circles, position, wrapWidth) ||
        cones.any((cone) => coneContains(cone, position, wrapWidth));
  }

  bool heardAt(Offset position, double wrapWidth) =>
      sonars.any((beam) => beam.contains(position, wrapWidth));

  static bool _inside(
      List<(Offset, double)> circles, Offset position, double wrapWidth) {
    for (final (center, radius) in circles) {
      var dx = (position.dx - center.dx).abs();
      if (wrapWidth > 0) {
        dx %= wrapWidth;
        dx = min(dx, wrapWidth - dx);
      }
      final dy = position.dy - center.dy;
      if (dx * dx + dy * dy <= radius * radius) return true;
    }
    return false;
  }

  /// Where the ship is [share] (0..1) of the way along the route, and the
  /// outbound heading there.
  (Offset, double) at(double share) {
    var total = 0.0;
    for (var i = 1; i < route.length; i++) {
      total += (route[i] - route[i - 1]).distance;
    }
    var left = total * share;
    for (var i = 1; i < route.length; i++) {
      final leg = route[i] - route[i - 1];
      if (left <= leg.distance || i == route.length - 1) {
        final t = leg.distance <= 0 ? 0.0 : min(1.0, left / leg.distance);
        return (route[i - 1] + leg * t, atan2(leg.dy, leg.dx));
      }
      left -= leg.distance;
    }
    return (route.first, 0);
  }

  @override
  bool operator ==(Object other) =>
      other is FleetVoyage &&
      other.fleet.departAt == fleet.departAt &&
      other.fleet.arriveAt == fleet.arriveAt &&
      other.fleet.returnAt == fleet.returnAt &&
      listEquals(other.route, route) &&
      other.from == from &&
      other.to == to &&
      other.color == color &&
      other.showRoute == showRoute &&
      other.navy == navy &&
      listEquals(other.radars, radars) &&
      listEquals(other.cones, cones) &&
      listEquals(other.sonars, sonars) &&
      other.mine == mine;

  @override
  int get hashCode => Object.hash(fleet.departAt, fleet.arriveAt,
      fleet.returnAt, Object.hashAll(route), from, to, color, showRoute, navy);
}

/// A fleet's arrowhead, [length] long, pointing along [angle].
void drawShip(
  Canvas canvas,
  Offset center,
  double angle,
  double length,
  Color color,
) {
  final u = length;
  final arrow = Path()
    ..moveTo(0.5 * u, 0)
    ..lineTo(-0.4 * u, -0.38 * u)
    ..lineTo(-0.18 * u, 0)
    ..lineTo(-0.4 * u, 0.38 * u)
    ..close();

  canvas.save();
  canvas.translate(center.dx, center.dy);
  canvas.rotate(angle);
  canvas.drawPath(arrow, Paint()..color = color);
  canvas.restore();
}

void _dottedLine(Canvas canvas, Offset from, Offset to, double gap, Paint dot) {
  final delta = to - from;
  final length = delta.distance;
  if (length <= 0 || gap <= 0) return;
  for (var d = 0.0; d <= length; d += gap) {
    canvas.drawCircle(from + delta * (d / length), gap * 0.22, dot);
  }
}

/// Road-marking dashes along [points]: white blocks with a faint edge so they
/// read on any background. The spacing carries over the bends.
void _dashedLine(Canvas canvas, List<Offset> points, double unit,
    [Color color = Colors.white, double flow = 0]) {
  if (unit <= 0) return;
  final path = Path()..moveTo(points.first.dx, points.first.dy);
  for (final p in points.skip(1)) {
    path.lineTo(p.dx, p.dy);
  }
  final edge = Paint()
    ..style = PaintingStyle.stroke
    ..color = Colors.black.withAlpha(90)
    ..strokeWidth = unit * 0.2;
  final dash = Paint()
    ..style = PaintingStyle.stroke
    ..color = color
    ..strokeWidth = unit * 0.13;
  for (final line in path.computeMetrics()) {
    // [flow] (0..1) slides the dashes one spacing toward the far end.
    for (var d = (flow - 1) * unit * 0.7; d < line.length; d += unit * 0.7) {
      final end = d + unit * 0.42;
      if (end <= 0) continue;
      canvas.drawPath(
          line.extractPath(d - unit * 0.03, end + unit * 0.03), edge);
      canvas.drawPath(line.extractPath(d, end), dash);
    }
  }
}

/// The yellow route between two linked ports.
class PortRoutePainter extends CustomPainter {
  final List<Offset> points;
  final double size;
  final double wrapWidth;

  /// Where closed chokepoints cut the route.
  final List<Offset> crosses;

  PortRoutePainter({
    required this.points,
    this.crosses = const [],
    required this.flow,
    required this.size,
    this.wrapWidth = 0,
  }) : super(repaint: flow);

  /// Drives the dashes along the route.
  final Animation<double> flow;

  @override
  void paint(Canvas canvas, Size canvasSize) {
    if (points.length < 2) return;
    final shifts = wrapWidth > 0
        ? [-wrapWidth, 0.0, wrapWidth, wrapWidth * 2]
        : [0.0];
    for (final shift in shifts) {
      canvas.save();
      canvas.translate(shift, 0);
      _dashedLine(canvas, points, size, GameRules.portColor, flow.value);
      final r = size * 0.45;
      for (final c in crosses) {
        for (final (color, width) in [
          (Colors.white, size * 0.34),
          (ConqueraColors.danger, size * 0.2),
        ]) {
          final paint = Paint()
            ..color = color
            ..strokeWidth = width
            ..strokeCap = StrokeCap.round;
          canvas.drawLine(c + Offset(-r, -r), c + Offset(r, r), paint);
          canvas.drawLine(c + Offset(-r, r), c + Offset(r, -r), paint);
        }
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant PortRoutePainter old) =>
      !listEquals(old.points, points) ||
      !listEquals(old.crosses, crosses) ||
      old.size != size ||
      old.wrapWidth != wrapWidth;
}

/// Draws the ships where they are right now. [repaint] drives the movement,
/// so nothing is read from or written to the server while they sail.
class FleetPainter extends CustomPainter {
  final List<FleetVoyage> voyages;

  /// Icon size in map units.
  final double size;
  final double wrapWidth;

  /// Drives the dashes along a shown route.
  final Animation<double> flow;

  /// The camera, the zoom at which numbers show, and their height.
  final ValueListenable<Matrix4> transform;
  final double powerMinScale;
  final double numberSize;

  FleetPainter({
    required this.voyages,
    required this.transform,
    required this.powerMinScale,
    required this.numberSize,
    required this.size,
    required this.flow,
    this.wrapWidth = 0,
    required Listenable repaint,
  }) : super(repaint: Listenable.merge([repaint, flow, transform]));

  /// 0 (zoomed out) to 1, matching how territory power fades in.
  double get _numberOpacity {
    final from = powerMinScale * 0.8;
    final t = ((transform.value.getMaxScaleOnAxis() - from) /
            (powerMinScale - from))
        .clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  /// The navy figure above a ship, sized like a territory's power.
  void _drawNavy(Canvas canvas, Offset ship, int navy) {
    final opacity = _numberOpacity;
    if (opacity <= 0) return;
    final painter = TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(
        text: '$navy',
        style: ConqueraText.label.copyWith(
          fontSize: 100,
          letterSpacing: 0,
          fontWeight: FontWeight.w600,
          color: GameRules.navyColor.withAlpha((255 * opacity).round()),
        ),
      ),
    )..layout();
    canvas.save();
    canvas.translate(ship.dx, ship.dy - size * 0.45);
    canvas.scale(numberSize / 100);
    painter.paint(canvas, Offset(-painter.width / 2, -painter.height));
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size canvasSize) {
    final now = ServerClock.now();
    final shifts = wrapWidth > 0
        ? [-wrapWidth, 0.0, wrapWidth, wrapWidth * 2]
        : [0.0];
    for (final shift in shifts) {
      canvas.save();
      canvas.translate(shift, 0);
      // Routes first, so no line runs over a ship.
      for (final v in voyages) {
        if (v.showRoute) {
          final line = [v.from, ...v.route, v.to];
          // The dashes run the way the fleet is heading.
          _dashedLine(
            canvas,
            v.fleet.returnAt != null ? line.reversed.toList() : line,
            size,
            Colors.white,
            flow.value,
          );
        }
      }
      for (final v in voyages) {
        final (position, heading) = v.at(v.fleet.progress(now));
        final heard = v.heardAt(position, wrapWidth);
        if (!heard && !v.visibleAt(position, wrapWidth)) continue;
        final angle = heading + (v.fleet.returnAt != null ? pi : 0);
        drawShip(canvas, position, angle, size, v.color);
        if (v.navy != null && (v.mine || heard)) _drawNavy(canvas, position, v.navy!);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant FleetPainter old) =>
      !listEquals(old.voyages, voyages) ||
      old.size != size ||
      old.wrapWidth != wrapWidth;
}

/// The "current position" strip in the navy menu: port, dotted route, target.
class VoyageTrackPainter extends CustomPainter {
  final double progress;
  final bool returning;
  final Color color;

  VoyageTrackPainter({
    required this.progress,
    required this.returning,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const inset = 16.0;
    final y = size.height / 2;
    final from = Offset(inset, y);
    final to = Offset(size.width - inset, y);
    final dot = Paint()..color = ConqueraColors.muted;
    _dottedLine(canvas, from, to, 9, dot);
    canvas.drawCircle(from, 4, dot);
    canvas.drawCircle(to, 4, dot);
    drawShip(canvas, Offset.lerp(from, to, progress)!, returning ? pi : 0, 22,
        color);
  }

  @override
  bool shouldRepaint(covariant VoyageTrackPainter old) =>
      old.progress != progress ||
      old.returning != returning ||
      old.color != color;
}

/// A light blue border around each territory your fleet is waiting off.
class StationPainter extends CustomPainter {
  static const Color color = Color(0xFF7CC4FF);

  final List<Path> paths;

  /// Current map zoom, so the border keeps one thickness on screen.
  final double scale;
  final double wrapWidth;

  StationPainter({
    required this.paths,
    required this.scale,
    this.wrapWidth = 0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (paths.isEmpty || scale <= 0) return;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 3 / scale
      ..color = color;
    final copies = wrapWidth > 0 ? 2 : 1;
    for (var i = 0; i < copies; i++) {
      canvas.save();
      canvas.translate(i * wrapWidth, 0);
      for (final path in paths) {
        canvas.drawPath(path, line);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant StationPainter old) =>
      !listEquals(old.paths, paths) ||
      old.scale != scale ||
      old.wrapWidth != wrapWidth;
}
