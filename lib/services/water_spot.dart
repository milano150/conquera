import 'dart:math';

import 'package:flutter/painting.dart';

import '../models/province.dart';

/// A point in open water close to [target], on the side facing [from].
/// Searches rings of growing radius around the country's anchor.
Offset findWaterSpot({
  required Province target,
  required Offset from,
  required Iterable<Province> all,
  required double mapWidth,
  required double clearance,
}) {
  final start = target.anchor;
  var dx = from.dx - start.dx;
  // The world wraps: face the base the short way round.
  if (mapWidth > 0) dx -= mapWidth * (dx / mapWidth).round();
  final heading = atan2(from.dy - start.dy, dx);
  bool isOpen(Offset p) => _isOpen(p, all, mapWidth, clearance);

  final step = max(clearance / 2, 0.5);
  final limit = target.bounds.longestSide + clearance * 8;
  for (var r = step; r <= limit; r += step) {
    // 0, +15, -15, +30, -30 ... degrees from the heading.
    for (var i = 0; i < 24; i++) {
      final turn = ((i + 1) ~/ 2) * (i.isOdd ? 1 : -1) * pi / 12;
      final p = start + Offset.fromDirection(heading + turn, r);
      if (isOpen(p)) return p;
    }
  }
  return start + Offset.fromDirection(heading, clearance * 3);
}

/// The first open water on the straight line from [province]'s centre toward
/// [toward], so a ship stays on its drawn route. Null if the first half of
/// the line is all land.
Offset? findWaterOnLine({
  required Province province,
  required Offset toward,
  required Iterable<Province> all,
  required double mapWidth,
  required double clearance,
}) {
  var delta = toward - province.anchor;
  if (mapWidth > 0) {
    delta -= Offset(mapWidth * (delta.dx / mapWidth).round(), 0);
  }
  final length = delta.distance;
  final step = max(clearance / 2, 0.5);
  for (var d = step; d <= length / 2; d += step) {
    final p = province.anchor + delta * (d / length);
    if (_isOpen(p, all, mapWidth, clearance)) return p;
  }
  return null;
}

bool _isOpen(
  Offset p,
  Iterable<Province> all,
  double mapWidth,
  double clearance,
) {
  bool isLand(Offset point) {
    final x = mapWidth > 0 ? point.dx % mapWidth : point.dx;
    final q = Offset(x, point.dy);
    return all.any((c) => c.bounds.contains(q) && c.path.contains(q));
  }

  return !isLand(p) &&
      !isLand(p.translate(clearance, 0)) &&
      !isLand(p.translate(-clearance, 0)) &&
      !isLand(p.translate(0, clearance)) &&
      !isLand(p.translate(0, -clearance));
}
