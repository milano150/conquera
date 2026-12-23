import 'dart:math';

import 'package:flutter/painting.dart';

/// What one sonar reaches. Light goes out over the water from many points
/// along its territory's coast and stops at the first land, so islands and
/// headlands cast shadows.
class SonarBeam {
  static const int _rays = 540;
  static const int _steps = 100;
  static const int _maxSources = 24;

  /// The sonar itself: the sweep turns around this point.
  final Offset hub;
  final double radius;

  /// Each light source and how far its rays get, clockwise from due east.
  final List<(Offset, List<double>)> sources;

  /// Everything lit.
  final Path area;

  SonarBeam._(this.hub, this.radius, this.sources, this.area);

  /// How far the light can be from [hub].
  double get extent => sources.fold(radius, (most, s) {
        final far = (s.$1 - hub).distance + radius;
        return far > most ? far : most;
      });

  /// [coast] is the shape of the sonar's territory; [isLand] answers for any
  /// map point.
  factory SonarBeam.cast(
      Path coast, Offset hub, double radius, bool Function(Offset) isLand) {
    final step = radius / _steps;
    // Land is looked up once per small square, as many rays cross each one.
    final cells = <(int, int), bool>{};
    bool land(Offset p) {
      final x = (p.dx / step).floor(), y = (p.dy / step).floor();
      return cells[(x, y)] ??=
          isLand(Offset((x + 0.5) * step, (y + 0.5) * step));
    }

    double travel(Offset from, double angle, double limit) {
      final dir = Offset(cos(angle), sin(angle));
      var d = 0.0;
      while (d < limit && !land(from + dir * (d + step))) {
        d += step;
      }
      return min(d, limit);
    }

    final sources = <(Offset, List<double>)>[];
    final area = Path();
    for (final origin in _seaPoints(coast, radius, step, land, travel)) {
      final reach = <double>[];
      for (var i = 0; i < _rays; i++) {
        final angle = 2 * pi * i / _rays;
        final d = travel(origin, angle, radius);
        reach.add(d);
        final p = origin + Offset(cos(angle), sin(angle)) * d;
        i == 0 ? area.moveTo(p.dx, p.dy) : area.lineTo(p.dx, p.dy);
      }
      area.close();
      sources.add((origin, reach));
    }
    return SonarBeam._(hub, radius, sources, area);
  }

  /// Points just off the coast, spread all the way around it. Lakes and the
  /// slivers between borders are left out: a point counts as sea only if
  /// light gets a fair distance from it.
  static List<Offset> _seaPoints(
    Path coast,
    double radius,
    double step,
    bool Function(Offset) land,
    double Function(Offset, double, double) travel,
  ) {
    final found = <Offset>[];
    for (final line in coast.computeMetrics()) {
      final gap = max(step * 3, line.length / 200);
      for (var d = 0.0; d < line.length; d += gap) {
        final tangent = line.getTangentForOffset(d);
        if (tangent == null) continue;
        final normal = Offset(-tangent.vector.dy, tangent.vector.dx);
        for (final off in [step * 2.5, -step * 2.5]) {
          final p = tangent.position + normal * off;
          if (land(p)) continue;
          if (found.any((q) => (q - p).distance < radius * 0.08)) continue;
          final open = Iterable<int>.generate(16).any(
              (i) => travel(p, 2 * pi * i / 16, radius * 0.3) >= radius * 0.3);
          if (open) found.add(p);
        }
      }
    }
    if (found.length <= _maxSources) return found;
    return [
      for (var i = 0; i < _maxSources; i++)
        found[i * found.length ~/ _maxSources],
    ];
  }

  /// True if [point] is lit, on a map [wrapWidth] wide.
  bool contains(Offset point, double wrapWidth) {
    for (final (origin, reach) in sources) {
      var dx = point.dx - origin.dx;
      if (wrapWidth > 0) dx -= wrapWidth * (dx / wrapWidth).round();
      final dy = point.dy - origin.dy;
      final turn = (atan2(dy, dx) / (2 * pi)) % 1.0;
      final i = (turn * _rays).round() % _rays;
      if (sqrt(dx * dx + dy * dy) <= reach[i]) return true;
    }
    return false;
  }
}
