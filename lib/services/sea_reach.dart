import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../config/chokepoints.dart';
import '../models/province.dart';

/// Works out which coasts a navy can really sail to. The map is drawn once
/// into a small land / water grid and distances are measured through water
/// only, so closed seas (the Caspian) can't be reached from outside.
class SeaReach {
  /// Grid cells across the world. More cells keep narrower straits open but
  /// cost more memory and time.
  static const int _width = 1600;

  final List<Province> provinces;
  final ui.Size mapSize;

  SeaReach._(this.provinces, this.mapSize, this._land, this._height);

  final Uint8List _land;
  final int _height;
  final Map<String, List<int>> _coasts = {};

  double get _cell => mapSize.width / _width;

  static Future<SeaReach> build(
      List<Province> provinces, ui.Size mapSize) async {
    final height = (_width * mapSize.height / mapSize.width).ceil();
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)
      ..scale(_width / mapSize.width);
    final paint = ui.Paint()..isAntiAlias = false;
    for (final p in provinces) {
      canvas.drawPath(p.path, paint);
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(_width, height);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    picture.dispose();
    image.dispose();
    final land = Uint8List(_width * height);
    for (var i = 0; i < land.length; i++) {
      if (bytes!.getUint8(i * 4 + 3) >= 128) land[i] = 1;
    }
    return SeaReach._(provinces, mapSize, land, height);
  }

  /// The four cells touching [i]; the world wraps sideways.
  Iterable<int> _sides(int i) sync* {
    final x = i % _width, y = i ~/ _width;
    yield y * _width + (x + 1) % _width;
    yield y * _width + (x - 1 + _width) % _width;
    if (y > 0) yield i - _width;
    if (y < _height - 1) yield i + _width;
  }

  /// Water cells lying against the shore of [province].
  List<int> _coastOf(Province province) => _coasts[province.id] ??= () {
        final found = <int>{};
        final b = province.bounds;
        final left = max(0, (b.left / _cell).floor());
        final right = min(_width - 1, (b.right / _cell).ceil());
        final top = max(0, (b.top / _cell).floor());
        final bottom = min(_height - 1, (b.bottom / _cell).ceil());
        for (var y = top; y <= bottom; y++) {
          for (var x = left; x <= right; x++) {
            final i = y * _width + x;
            if (_land[i] == 0) continue;
            final water = [for (final n in _sides(i)) if (_land[n] == 0) n];
            if (water.isEmpty) continue;
            final centre = ui.Offset((x + 0.5) * _cell, (y + 0.5) * _cell);
            if (province.path.contains(centre)) found.addAll(water);
          }
        }
        return found.toList();
      }();

  /// Ids of the territories whose shore is at most [range] (map units) of
  /// open water away from the shore of [from].
  Set<String> reachableFrom(Province from, double range) {
    final limit = range / _cell;
    final dist = <int, double>{};
    final queue = Queue<int>();
    for (final i in _coastOf(from)) {
      dist[i] = 0;
      queue.add(i);
    }
    while (queue.isNotEmpty) {
      final i = queue.removeFirst();
      final x = i % _width, y = i ~/ _width;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          final ny = y + dy;
          if ((dx == 0 && dy == 0) || ny < 0 || ny >= _height) continue;
          final nx = (x + dx + _width) % _width;
          final n = ny * _width + nx;
          if (_land[n] == 1) continue;
          // No slipping diagonally between two pieces of land.
          if (dx != 0 &&
              dy != 0 &&
              _land[y * _width + nx] == 1 &&
              _land[ny * _width + x] == 1) {
            continue;
          }
          final d = dist[i]! + (dx != 0 && dy != 0 ? 1.41421 : 1.0);
          if (d > limit || d >= (dist[n] ?? double.infinity)) continue;
          dist[n] = d;
          queue.add(n);
        }
      }
    }
    return {
      for (final p in provinces)
        if (p.id != from.id && _coastOf(p).any(dist.containsKey)) p.id,
    };
  }

  /// Countries whose land a trade route may cut through: canals (Suez,
  /// Panama) and straits too narrow to stay open on the grid (Gibraltar,
  /// Bosphorus, the Danish straits).
  static const _passages = {
    'EG', 'PA', 'ES', 'MA', 'TR', 'DK', 'SE', 'DJ', 'YE' //
  };

  late final Set<int> _canalCells = () {
    final cells = <int>{};
    for (final p in provinces) {
      if (!_passages.contains(p.id.split('-').first)) continue;
      final b = p.bounds;
      final right = min(_width - 1, (b.right / _cell).ceil());
      final bottom = min(_height - 1, (b.bottom / _cell).ceil());
      for (var y = max(0, (b.top / _cell).floor()); y <= bottom; y++) {
        for (var x = max(0, (b.left / _cell).floor()); x <= right; x++) {
          final i = y * _width + x;
          if (_land[i] == 1 &&
              p.path.contains(
                  ui.Offset((x + 0.5) * _cell, (y + 0.5) * _cell))) {
            cells.add(i);
          }
        }
      }
    }
    return cells;
  }();

  /// Points every half cell along [route], wrapped onto the map.
  List<ui.Offset> _samples(List<ui.Offset> route) {
    final out = <ui.Offset>[];
    for (var i = 1; i < route.length; i++) {
      final steps =
          max(1, ((route[i] - route[i - 1]).distance / _cell * 2).ceil());
      for (var k = 0; k <= steps; k++) {
        final p = ui.Offset.lerp(route[i - 1], route[i], k / steps)!;
        out.add(ui.Offset(p.dx % mapSize.width, p.dy));
      }
    }
    return out;
  }

  bool _near(ui.Offset p, List<String> ids, int reach) {
    for (final c in provinces) {
      if (!ids.contains(c.id) ||
          !c.bounds.inflate((reach + 1) * _cell).contains(p)) {
        continue;
      }
      if (c.path.contains(p)) return true;
      for (var r = 1; r <= reach; r++) {
        for (var a = 0; a < 16; a++) {
          if (c.path
              .contains(p + ui.Offset.fromDirection(a * pi / 8, r * _cell))) {
            return true;
          }
        }
      }
    }
    return false;
  }

  /// Where each chokepoint on [route] is crossed, by chokepoint name.
  Map<String, ui.Offset> chokesOn(List<ui.Offset> route) {
    final samples = _samples(route);
    final out = <String, ui.Offset>{};
    for (final c in Chokepoint.all) {
      final hits = [
        for (final side in c.sides)
          [for (final p in samples) if (_near(p, side, c.reach)) p],
      ];
      if (hits.any((h) => h.isEmpty)) continue;
      if (hits.length == 1) {
        out[c.name] = hits.first[hits.first.length ~/ 2];
        continue;
      }
      // A strait: halfway between the closest points by its two shores.
      var best = double.infinity;
      for (final a in hits.first) {
        for (final b in hits.last) {
          final d = (a - b).distanceSquared;
          if (d < best) {
            best = d;
            out[c.name] = (a + b) / 2;
          }
        }
      }
    }
    return out;
  }

  /// Points through open water from the shore of [from] to the shore of
  /// [to], or null if no sea joins them. The x values run on past the map
  /// edge when the route wraps round the world.
  /// With [canals], it may also pass through the canals and straits above.
  List<ui.Offset>? route(Province from, Province to, {bool canals = false}) {
    bool blocked(int i) =>
        _land[i] == 1 && !(canals && _canalCells.contains(i));
    final goals = _coastOf(to).toSet();
    if (goals.isEmpty) return null;
    final cost = <int, double>{};
    final parent = <int, int>{};
    final open = _Heap();
    for (final i in _coastOf(from)) {
      cost[i] = 0;
      open.add(0, i);
    }
    int? found;
    while (!open.isEmpty) {
      final (c, i) = open.removeFirst();
      if (c > cost[i]!) continue;
      if (goals.contains(i)) {
        found = i;
        break;
      }
      final x = i % _width, y = i ~/ _width;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          final ny = y + dy;
          if ((dx == 0 && dy == 0) || ny < 0 || ny >= _height) continue;
          final nx = (x + dx + _width) % _width;
          final n = ny * _width + nx;
          if (blocked(n)) continue;
          if (dx != 0 &&
              dy != 0 &&
              blocked(y * _width + nx) &&
              blocked(ny * _width + x)) {
            continue;
          }
          // Hugging the shore costs more, so ships keep some sea room.
          final shore = _sides(n).any((s) => _land[s] == 1) ? 2.0 : 1.0;
          // Cutting through land costs more, so open water wins if close.
          final toll = _land[n] == 1 ? 6.0 : shore;
          final d = c + (dx != 0 && dy != 0 ? 1.41421 : 1.0) * toll;
          if (d >= (cost[n] ?? double.infinity)) continue;
          cost[n] = d;
          parent[n] = i;
          open.add(d, n);
        }
      }
    }
    if (found == null) return null;

    final cells = <int>[found];
    while (parent.containsKey(cells.last)) {
      cells.add(parent[cells.last]!);
    }
    // Cell centres, unwrapped so neighbours never jump across the world.
    final points = <ui.Offset>[];
    for (final i in cells.reversed) {
      var x = (i % _width + 0.5);
      if (points.isNotEmpty) {
        x += _width * ((points.last.dx - x) / _width).round();
      }
      points.add(ui.Offset(x, i ~/ _width + 0.5));
    }
    return [for (final p in _smooth(points)) p * _cell];
  }

  /// Drops points that can be skipped by sailing straight (grid units).
  List<ui.Offset> _smooth(List<ui.Offset> points) {
    if (points.length < 3) return points;
    final out = [points.first];
    var from = 0;
    for (var i = 2; i < points.length; i++) {
      if (!_clear(points[from], points[i])) {
        from = i - 1;
        out.add(points[from]);
      }
    }
    out.add(points.last);
    return out;
  }

  bool _clear(ui.Offset a, ui.Offset b) {
    final steps = ((b - a).distance * 3).ceil();
    for (var k = 1; k < steps; k++) {
      final p = ui.Offset.lerp(a, b, k / steps)!;
      final x = p.dx.floor() % _width;
      final i = p.dy.floor() * _width + x;
      // Stay a cell off land, the same sea room the search prefers.
      if (_land[i] == 1 || _sides(i).any((n) => _land[n] == 1)) return false;
    }
    return true;
  }
}

/// A minimal priority queue of (cost, cell), cheapest first.
class _Heap {
  final List<(double, int)> _items = [];

  bool get isEmpty => _items.isEmpty;

  void add(double cost, int cell) {
    _items.add((cost, cell));
    var i = _items.length - 1;
    while (i > 0) {
      final up = (i - 1) ~/ 2;
      if (_items[up].$1 <= cost) break;
      _items[i] = _items[up];
      i = up;
    }
    _items[i] = (cost, cell);
  }

  (double, int) removeFirst() {
    final first = _items.first;
    final last = _items.removeLast();
    if (_items.isNotEmpty) {
      var i = 0;
      while (true) {
        var child = i * 2 + 1;
        if (child >= _items.length) break;
        if (child + 1 < _items.length &&
            _items[child + 1].$1 < _items[child].$1) {
          child++;
        }
        if (_items[child].$1 >= last.$1) break;
        _items[i] = _items[child];
        i = child;
      }
      _items[i] = last;
    }
    return first;
  }
}
