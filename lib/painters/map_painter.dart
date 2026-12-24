import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../config/game_rules.dart';
import '../models/province.dart';
import '../theme/conquera_theme.dart';
import '../services/sonar_beam.dart';

/// The base layer: every province, drawn once.
///
/// This layer knows nothing about selection, so tapping a country never
/// repaints it, and neither does panning or zooming. It only repaints
/// when the province list or an owner color changes.
class MapPainter extends CustomPainter {
  final List<Province> provinces;

  /// provinceId -> color drawn over the land fill. Missing = neutral.
  final Map<String, Color> ownerFillColors;

  /// Provinces left out of this layer (the battle layer draws them itself,
  /// e.g. while one shakes).
  final Set<String> hiddenIds;
  final Color? _fillColor;
  final Color? _strokeColor;
  Color get fillColor => _fillColor ?? ConqueraColors.land;
  Color get strokeColor => _strokeColor ?? ConqueraColors.border;
  final double strokeWidth;

  MapPainter({
    required this.provinces,
    this.ownerFillColors = const <String, Color>{},
    this.hiddenIds = const <String>{},
    Color? fillColor,
    Color? strokeColor,
    this.strokeWidth = 0.5,
    this.wrapWidth = 0,
    this.cull,
    this.glow = true,
  })  : _fillColor = fillColor,
        _strokeColor = strokeColor;

  /// Width of one world in map units. When set, the layer is drawn twice
  /// side by side so the map can wrap around horizontally.
  final double wrapWidth;

  /// Only provinces touching this part of the scene are drawn. Null = all.
  final Rect? cull;

  /// False keeps the fills flat even in neon mode (the rate map).
  final bool glow;

  double _copyShift = 0;

  /// The same layer, drawing only what touches [area].
  MapPainter culledTo(Rect area) => MapPainter(
        provinces: provinces,
        ownerFillColors: ownerFillColors,
        hiddenIds: hiddenIds,
        fillColor: _fillColor,
        strokeColor: _strokeColor,
        strokeWidth: strokeWidth,
        wrapWidth: wrapWidth,
        cull: area,
        glow: glow,
      );

  @override
  void paint(Canvas canvas, Size size) {
    final copies = wrapWidth > 0 ? 2 : 1;
    for (var i = 0; i < copies; i++) {
      canvas.save();
      canvas.translate(i * wrapWidth, 0);
      _copyShift = i * wrapWidth;
      _paintOnce(canvas, size);
      canvas.restore();
    }
  }

  void _paintOnce(Canvas canvas, Size size) {
    final fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = fillColor;
    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..color = strokeColor
      ..strokeWidth = strokeWidth;

    // The visible part, in this copy's coordinates.
    final visible = cull?.shift(Offset(-_copyShift, 0));

    for (final province in provinces) {
      if (hiddenIds.contains(province.id)) continue;
      if (visible != null && !visible.overlaps(province.bounds)) continue;
      canvas.drawPath(province.path, fillPaint);

      final ownerColor = ownerFillColors[province.id];
      if (ownerColor != null && glow && ConqueraColors.neon) {
        // Neon look: soft glow, translucent vivid fill, bright edge.
        final neon = _neon(ownerColor);
        canvas.drawPath(
          province.path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round
            ..strokeWidth = strokeWidth * 5
            ..color = neon.withAlpha(120)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.2),
        );
        canvas.drawPath(
          province.path,
          Paint()
            ..style = PaintingStyle.fill
            ..color = neon.withAlpha(150),
        );
        canvas.drawPath(
          province.path,
          Paint()
            ..style = PaintingStyle.stroke
            ..isAntiAlias = true
            ..strokeJoin = StrokeJoin.round
            ..strokeWidth = strokeWidth * 1.6
            ..color = neon,
        );
        continue;
      }
      if (ownerColor != null) {
        canvas.drawPath(
          province.path,
          Paint()
            ..style = PaintingStyle.fill
            ..color = ownerColor,
        );
      }

      canvas.drawPath(province.path, strokePaint);
    }
  }

  static final Map<int, Color> _neonCache = {};

  /// Pushes a player's color to a vivid, bright version for dark mode.
  static Color _neon(Color c) {
    return _neonCache.putIfAbsent(c.value, () {
      final h = HSLColor.fromColor(c.withAlpha(255));
      return h
          .withSaturation(h.saturation < 0.9 ? 0.9 : h.saturation)
          .withLightness(h.lightness.clamp(0.52, 0.62).toDouble())
          .toColor();
    });
  }

  @override
  bool shouldRepaint(covariant MapPainter oldDelegate) {
    return oldDelegate.cull != cull || oldDelegate.provinces.length != provinces.length ||
        !mapEquals(oldDelegate.ownerFillColors, ownerFillColors) ||
        !setEquals(oldDelegate.hiddenIds, hiddenIds) ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.strokeColor != strokeColor ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.glow != glow ||
        oldDelegate.wrapWidth != wrapWidth;
  }
}

/// The base layer, smoothed. Territory shapes are never redrawn while the
/// camera moves: a picture of the whole world is drawn instead, and once
/// the camera rests, a sharp picture of the visible area is laid on top.
class CachedMapLayer extends StatefulWidget {
  final Size size;
  final Size viewport;
  final MapPainter painter;
  final TransformationController transform;

  const CachedMapLayer({
    super.key,
    required this.size,
    required this.viewport,
    required this.painter,
    required this.transform,
  });

  @override
  State<CachedMapLayer> createState() => _CachedMapLayerState();
}

class _CachedMapLayerState extends State<CachedMapLayer> {
  /// Longest side of the world picture, in pixels (limits memory).
  static const double _maxSide = 4096;

  /// How long the camera must rest before the sharp picture is drawn.
  static const Duration _settle = Duration(milliseconds: 140);

  /// Extra area around the screen in the sharp picture, on each side.
  static const double _margin = 0.2;

  final ValueNotifier<int> _repaint = ValueNotifier(0);
  ui.Image? _world;
  ui.Image? _sharp;
  Rect _worldRect = Rect.zero;
  Rect _sharpRect = Rect.zero;
  double _worldPpu = 1;
  double _sharpPpu = 0;
  double _dpr = 1;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    widget.transform.addListener(_onMove);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dpr = MediaQuery.devicePixelRatioOf(context);
    _redraw();
  }

  @override
  void didUpdateWidget(CachedMapLayer old) {
    super.didUpdateWidget(old);
    if (old.transform != widget.transform) {
      old.transform.removeListener(_onMove);
      widget.transform.addListener(_onMove);
    }
    if (old.size != widget.size ||
        widget.painter.shouldRepaint(old.painter)) {
      if (old.size != widget.size || !_patch(old.painter)) _redraw();
    } else if (old.viewport != widget.viewport) {
      _onMove();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.transform.removeListener(_onMove);
    _repaint.dispose();
    _world?.dispose();
    _sharp?.dispose();
    super.dispose();
  }

  void _onMove() {
    _timer?.cancel();
    _timer = Timer(_settle, _renderSharp);
  }

  ui.Image _picture(MapPainter painter, Rect rect, double ppu) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(ppu)
      ..translate(-rect.left, -rect.top);
    painter.paint(canvas, widget.size);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(
      max(1, (rect.width * ppu).ceil()),
      max(1, (rect.height * ppu).ceil()),
    );
    picture.dispose();
    return image;
  }

  /// Above this many changed territories a full redraw is simpler.
  static const int _maxPatches = 24;

  /// When only a few territories changed color (a claim, an attack), redraws
  /// just their surroundings on top of the existing pictures. False if a
  /// full redraw is needed.
  bool _patch(MapPainter old) {
    final now = widget.painter;
    final world = _world;
    if (world == null ||
        old.provinces.length != now.provinces.length ||
        old.fillColor != now.fillColor ||
        old.strokeColor != now.strokeColor ||
        old.strokeWidth != now.strokeWidth ||
        old.wrapWidth != now.wrapWidth) {
      return false;
    }
    final dirty = <Rect>[];
    for (final p in now.provinces) {
      if (old.ownerFillColors[p.id] == now.ownerFillColors[p.id] &&
          old.hiddenIds.contains(p.id) == now.hiddenIds.contains(p.id)) {
        continue;
      }
      // Room for the outline and the glow.
      final area = p.bounds.inflate(8);
      dirty.add(area);
      if (now.wrapWidth > 0) dirty.add(area.shift(Offset(now.wrapWidth, 0)));
      if (dirty.length > _maxPatches * 2) return false;
    }
    if (dirty.isEmpty) return true;

    _world = _patched(world, _worldRect, _worldPpu, dirty);
    world.dispose();
    final sharp = _sharp;
    if (sharp != null) {
      _sharp = _patched(sharp, _sharpRect, _sharpPpu, dirty);
      sharp.dispose();
    }
    _repaint.value++;
    return true;
  }

  /// A copy of [image] (showing [rect]) with the [dirty] areas redrawn.
  ui.Image _patched(ui.Image image, Rect rect, double ppu, List<Rect> dirty) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(ppu)
      ..translate(-rect.left, -rect.top);

    canvas.save();
    for (final area in dirty) {
      canvas.clipRect(area, clipOp: ui.ClipOp.difference, doAntiAlias: false);
    }
    _MapImagePainter._draw(canvas, image, rect.topLeft, ppu);
    canvas.restore();

    for (var i = 0; i < dirty.length; i++) {
      if (!dirty[i].overlaps(rect)) continue;
      canvas.save();
      canvas.clipRect(dirty[i], doAntiAlias: false);
      // Never paint the same spot twice (the colors are see-through).
      for (var j = 0; j < i; j++) {
        canvas.clipRect(dirty[j],
            clipOp: ui.ClipOp.difference, doAntiAlias: false);
      }
      widget.painter.culledTo(dirty[i].inflate(8)).paint(canvas, widget.size);
      canvas.restore();
    }

    final picture = recorder.endRecording();
    final result = picture.toImageSync(image.width, image.height);
    picture.dispose();
    return result;
  }

  /// The territories or their colors changed: redraw both pictures.
  void _redraw() {
    _world?.dispose();
    _world = null;
    _sharp?.dispose();
    _sharp = null;
    final wrap = widget.painter.wrapWidth;
    final width = wrap > 0 ? wrap : widget.size.width;
    if (width <= 0 || widget.size.height <= 0) return;
    _worldRect = Rect.fromLTWH(0, 0, width, widget.size.height);
    _worldPpu = _maxSide / _worldRect.longestSide;
    _world = _picture(widget.painter, _worldRect, _worldPpu);
    _renderSharp();
  }

  void _renderSharp() {
    final m = widget.transform.value;
    final s = m.getMaxScaleOnAxis();
    final ppu = s * _dpr;
    // The world picture is already sharp enough this far out.
    if (s > 0 && ppu > _worldPpu * 1.15 && !widget.viewport.isEmpty) {
      final view = Rect.fromLTWH(
        -m.storage[12] / s,
        -m.storage[13] / s,
        widget.viewport.width / s,
        widget.viewport.height / s,
      );
      final scene = Offset.zero & widget.size;
      final needed = view.intersect(scene);
      final covered = _sharp != null &&
          (_sharpPpu / ppu - 1).abs() < 0.02 &&
          _sharpRect.expandToInclude(needed) == _sharpRect;
      if (!covered) {
        final rect = Rect.fromLTRB(
          view.left - view.width * _margin,
          view.top - view.height * _margin,
          view.right + view.width * _margin,
          view.bottom + view.height * _margin,
        ).intersect(scene);
        if (!rect.isEmpty) {
          _sharp?.dispose();
          _sharp = _picture(widget.painter.culledTo(rect.inflate(10)), rect, ppu);
          _sharpRect = rect;
          _sharpPpu = ppu;
        }
      }
    }
    _repaint.value++;
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        size: widget.size,
        painter: _MapImagePainter(this),
      ),
    );
  }
}

class _MapImagePainter extends CustomPainter {
  final _CachedMapLayerState state;

  _MapImagePainter(this.state) : super(repaint: state._repaint);

  static void _draw(Canvas canvas, ui.Image image, Offset at, double ppu) {
    final size = Size(image.width.toDouble(), image.height.toDouble());
    canvas.drawImageRect(
      image,
      Offset.zero & size,
      at & size / ppu,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final world = state._world;
    if (world == null) return;
    final sharp = state._sharp;
    final wrap = state.widget.painter.wrapWidth;

    canvas.save();
    // No blurry fringe under the sharp picture.
    if (sharp != null) {
      canvas.clipRect(state._sharpRect, clipOp: ui.ClipOp.difference);
    }
    for (var i = 0; i < (wrap > 0 ? 2 : 1); i++) {
      _draw(canvas, world, Offset(i * wrap, 0), state._worldPpu);
    }
    canvas.restore();

    if (sharp != null) {
      _draw(canvas, sharp, state._sharpRect.topLeft, state._sharpPpu);
    }
  }

  @override
  bool shouldRepaint(covariant _MapImagePainter old) => true;
}

/// The selection layer: outlines one province on top of the base layer.
///
/// The outline is a dark casing with a white core, so it reads on land,
/// on sea, and later on any player color. Its width is divided by the
/// current zoom [scale], which keeps it the same thickness on screen at
/// every zoom level instead of ballooning when zoomed in.
class SelectionPainter extends CustomPainter {
  final Path? path;
  final double scale;

  static const double _casingPx = 3.4;
  static const double _corePx = 1.4;

  SelectionPainter({
    required this.path,
    required this.scale,
    this.wrapWidth = 0,
  });

  /// Width of one world in map units. When set, the layer is drawn twice
  /// side by side so the map can wrap around horizontally.
  final double wrapWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final copies = wrapWidth > 0 ? 2 : 1;
    for (var i = 0; i < copies; i++) {
      canvas.save();
      canvas.translate(i * wrapWidth, 0);
      _paintOnce(canvas, size);
      canvas.restore();
    }
  }

  void _paintOnce(Canvas canvas, Size size) {
    final selected = path;
    if (selected == null || scale <= 0) return;

    Paint line(Color color, double px) => Paint()
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..color = color
      ..strokeWidth = px / scale;

    canvas.drawPath(selected, line(ConqueraColors.ink, _casingPx));
    canvas.drawPath(selected, line(ConqueraColors.onInk, _corePx));
  }

  @override
  bool shouldRepaint(covariant SelectionPainter oldDelegate) {
    return !identical(oldDelegate.path, path) ||
        oldDelegate.scale != scale ||
        oldDelegate.wrapWidth != wrapWidth;
  }
}
/// Outlines the territories a missile can hit, in [color], at a constant
/// on-screen thickness.
class TargetPainter extends CustomPainter {
  final List<Path> paths;
  final double scale;
  final Color color;
  final double wrapWidth;

  TargetPainter({
    required this.paths,
    required this.scale,
    required this.color,
    this.wrapWidth = 0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (paths.isEmpty || scale <= 0) return;
    Paint line(Color c, double px) => Paint()
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..color = c
      ..strokeWidth = px / scale;
    final copies = wrapWidth > 0 ? 2 : 1;
    for (var i = 0; i < copies; i++) {
      canvas.save();
      canvas.translate(i * wrapWidth, 0);
      for (final p in paths) {
        canvas.drawPath(p, line(ConqueraColors.ink, 3.6));
        canvas.drawPath(p, line(color, 2));
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant TargetPainter old) =>
      !listEquals(old.paths, paths) ||
      old.scale != scale ||
      old.color != color ||
      old.wrapWidth != wrapWidth;
}

/// 0..1 opacity as a 0..255 alpha.
int _alpha(double opacity) => min(255, max(0, (opacity * 255).round()));

/// How a battle ended, as far as the battle layer is concerned.
enum BattleOutcome { pending, won, lost, abandoned }

/// Everything the [BattlePainter] needs to know about the running battle.
class BattleView {
  /// The attacker's provinces that take part, outlined in [attackerColor].
  final List<Path> attackerPaths;
  final Color attackerColor;

  /// The province under attack, outlined in [defenderColor], along with the
  /// defender's barracks that help defend it.
  final Path targetPath;
  final List<Path> defenderSupportPaths;
  final Color defenderColor;

  final BattleOutcome outcome;

  /// Unit vector pointing from the attackers toward the target: the way the
  /// sweep travels when the attack is won.
  final Offset sweepDirection;

  /// Opacity of the owner fill (0-255), so the sweep matches the map.
  final int fillAlpha;

  /// Whether the involved provinces get their pulsing border. On for a war,
  /// off when someone just annexes unclaimed land.
  final bool showOutlines;

  const BattleView({
    required this.attackerPaths,
    required this.attackerColor,
    required this.targetPath,
    this.defenderSupportPaths = const [],
    required this.defenderColor,
    required this.outcome,
    required this.sweepDirection,
    required this.fillAlpha,
    this.showOutlines = true,
  });
}

/// The battle layer, drawn between the base map and the badges:
///  * the borders of every involved province (the attacker's in its color,
///    the defender's in its color), gently pulsing;
///  * on a win, a circle that grows over the target from the side the attack
///    comes from ([BattleView.sweepDirection]), turning it from the defender's
///    color to the attacker's;
///  * on a loss, the same sweep goes halfway across the target, then pulls
///    back twice as fast (the base layer hides the target meanwhile).
///
/// [fx] runs 0..1 for the sweep (a loss uses the same value for the advance
/// and the retreat). [pulse] drives the outline.
/// Line widths are divided by the zoom so they stay the same on screen.
class BattlePainter extends CustomPainter {
  final BattleView view;
  final Animation<double> pulse;
  final Animation<double> fx;
  final TransformationController transform;

  static const double _casingPx = 3.0;
  static const double _corePx = 1.6;

  BattlePainter({
    required this.view,
    required this.pulse,
    required this.fx,
    required this.transform,
    this.wrapWidth = 0,
  }) : super(repaint: Listenable.merge([pulse, fx, transform]));

  /// Width of one world in map units. When set, the layer is drawn twice
  /// side by side so the map can wrap around horizontally.
  final double wrapWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final copies = wrapWidth > 0 ? 2 : 1;
    for (var i = 0; i < copies; i++) {
      canvas.save();
      canvas.translate(i * wrapWidth, 0);
      _paintOnce(canvas, size);
      canvas.restore();
    }
  }

  void _paintOnce(Canvas canvas, Size size) {
    final scale = transform.value.getMaxScaleOnAxis();
    if (scale <= 0) return;

    final t = fx.value;

    if (view.outcome == BattleOutcome.abandoned) {
      // The sweep in reverse: the owner's color draws back off the land.
      _paintSweep(
        canvas,
        1 - Curves.easeInOutSine.transform(t.clamp(0.0, 1.0)),
      );
    } else if (view.outcome == BattleOutcome.won && t > 0) {
      _paintSweep(canvas, Curves.easeInOutSine.transform(t.clamp(0.0, 1.0)));
    } else if (view.outcome == BattleOutcome.lost) {
      _paintTarget(canvas);
      final reach = _lossReach(t);
      if (reach > 0) _paintSweep(canvas, reach);
    }

    if (!view.showOutlines) return;

    final alpha = 0.6 + 0.4 * pulse.value;
    for (final path in view.attackerPaths) {
      _outline(canvas, path, view.attackerColor, scale, alpha);
    }
    for (final path in view.defenderSupportPaths) {
      _outline(canvas, path, view.defenderColor, scale, alpha);
    }
    _outline(
      canvas,
      view.targetPath,
      view.defenderColor,
      scale,
      alpha,
    );
  }

  void _outline(Canvas canvas, Path path, Color color, double scale, double a) {
    Paint line(Color c, double px) => Paint()
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..color = c
      ..strokeWidth = px / scale;

    canvas.drawPath(path, line(ConqueraColors.ink.withAlpha(_alpha(a)), _casingPx));
    canvas.drawPath(path, line(color.withAlpha(_alpha(a)), _corePx));
  }

  /// How far a failed attack's sweep has reached (0..1 of the full sweep):
  /// it advances to the halfway mark during the first two thirds of [t],
  /// then falls back to nothing in the last third, twice as fast.
  double _lossReach(double t) {
    const split = 2 / 3;
    if (t <= split) {
      return 0.5 * Curves.easeInOutSine.transform(t / split);
    }
    final back = ((t - split) / (1 - split)).clamp(0.0, 1.0);
    return 0.5 * (1 - Curves.easeInOutSine.transform(back));
  }

  /// The target as the base layer would draw it (the base layer hides it
  /// while a failed attack plays).
  void _paintTarget(Canvas canvas) {
    final path = view.targetPath;
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.fill
        ..color = ConqueraColors.land,
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.fill
        ..color = view.defenderColor.withAlpha(view.fillAlpha),
    );
  }

  /// Paints the attacker's color over the target as a circle that grows out
  /// of the side the attack comes from, like an expanding arc: its center is
  /// where the attackers meet the target's edge, and it ends up large enough
  /// to cover the whole territory, however big or small that is.
  void _paintSweep(Canvas canvas, double fraction) {
    final bounds = view.targetPath.getBounds();
    var d = view.sweepDirection;
    if (d.distance == 0) d = const Offset(1, 0);
    d = d / d.distance;

    // Entry point: the edge of the target's box facing the attackers.
    final halfExtent =
        d.dx.abs() * bounds.width / 2 + d.dy.abs() * bounds.height / 2;
    final entry = bounds.center - d * halfExtent;

    // Radius that reaches the farthest corner of the target.
    var maxRadius = 0.0;
    for (final corner in [
      bounds.topLeft,
      bounds.topRight,
      bounds.bottomLeft,
      bounds.bottomRight,
    ]) {
      maxRadius = max(maxRadius, (corner - entry).distance);
    }
    maxRadius *= 1.03;
    if (maxRadius <= 0) return;

    final radius = maxRadius * fraction.clamp(0.0, 1.0);
    if (radius <= 0) return;

    // Solid color all the way to the rim: blank the old owner's color, then
    // lay the new one on top, both inside the growing circle.
    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: entry, radius: radius)));
    canvas.drawPath(
      view.targetPath,
      Paint()
        ..style = PaintingStyle.fill
        ..color = ConqueraColors.land,
    );
    canvas.drawPath(
      view.targetPath,
      Paint()
        ..style = PaintingStyle.fill
        ..color = view.attackerColor.withAlpha(view.fillAlpha),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant BattlePainter oldDelegate) {
    return !identical(oldDelegate.view, view) ||
        !identical(oldDelegate.pulse, pulse) ||
        !identical(oldDelegate.fx, fx) ||
        !identical(oldDelegate.transform, transform) ||
        oldDelegate.wrapWidth != wrapWidth;
  }
}

/// One thing to draw on top of a province: its building icon and/or its
/// power. Plain data, so the painter can tell cheaply whether anything
/// changed.
class MapBadge {
  final Offset anchor;
  final IconData? icon;

  /// 0 means "nothing to show".
  final int power;

  /// Navy power of a naval base (drawn in blue as power/navy); null = not a
  /// naval base.
  final int? navy;

  /// How big the province is, in map units (about the width of its bounding
  /// box). Small countries get small badges, or only a dot when zoomed out.
  final double extent;

  /// The owner's color; the icon and number are drawn in a dark shade of it.
  final Color? color;

  /// 1 = fully visible; lower values fade the whole badge out.
  final double opacity;

  /// Draw a skull instead of the power number (mines blew up the attack).
  final bool skull;

  /// Draw the icon and number in white (the insurgent's hideout, which is
  /// shown brighter than the rest of the map).
  final bool light;

  const MapBadge({
    required this.anchor,
    this.icon,
    this.power = 0,
    this.navy,
    this.extent = double.infinity,
    this.color,
    this.opacity = 1,
    this.skull = false,
    this.light = false,
  });

  @override
  bool operator ==(Object other) =>
      other is MapBadge &&
      other.anchor == anchor &&
      other.icon == icon &&
      other.power == power &&
      other.navy == navy &&
      other.extent == extent &&
      other.color == color &&
      other.opacity == opacity &&
      other.skull == skull &&
      other.light == light;

  @override
  int get hashCode => Object.hash(anchor, icon, power, navy, extent, color, opacity, skull, light);
}

/// The badge layer: a building icon in the centre of each province that
/// has one, with its power as a small number right under it.
///
/// Badges are sized to their province, but never below a readable size:
///  * the icon is [iconSize] at most, and never more than [_iconShare] of
///    the province's [MapBadge.extent];
///  * a tiny country (the Maldives, Palau...) would get an unreadable icon
///    from that rule, so it is drawn at least [_tinyIconPx] pixels tall on
///    screen, even if that is bigger than the country itself;
///  * the power number follows the same rules with [powerSize] and
///    [_tinyPowerPx], and only shows once the map is zoomed in to
///    [powerMinScale].
///
/// Everything is drawn in a dark shade of the owner's color, so it reads as
/// part of the map instead of as black stickers.
///
/// It repaints whenever the pan/zoom [transform] changes, without any
/// widget rebuild, and caches its text so that stays cheap.
class BadgePainter extends CustomPainter {
  final List<MapBadge> badges;
  final TransformationController transform;

  /// Screen size, to skip badges that are out of view.
  final Size viewport;

  /// Zoom level (the viewer's scale) at which power numbers are fully
  /// visible. They start to fade in a little before that, see
  /// [_powerFadeStart].
  final double powerMinScale;

  /// Icon height and power-number font size, in map units.
  final double iconSize;
  final double powerSize;

  BadgePainter({
    required this.badges,
    required this.transform,
    required this.viewport,
    required this.powerMinScale,
    required this.iconSize,
    required this.powerSize,
    this.wrapWidth = 0,
  }) : super(repaint: transform);

  /// Largest icon / number, as a share of the province's extent.
  static const double _iconShare = 0.45;
  static const double _powerShare = 0.3;

  /// Power numbers begin to fade in at this share of [powerMinScale] and are
  /// fully visible at [powerMinScale].
  static const double _powerFadeStart = 0.8;

  /// Fade steps. The number's color is cached per step, so keep it small.
  static const int _powerFadeSteps = 12;

  /// Smallest icon / number height, in screen pixels. Tiny countries are
  /// drawn at this size, larger than the country itself.
  static const double _tinyIconPx = 14;
  static const double _tinyPowerPx = 12;

  /// How dark the owner's color gets for icons, and how opaque they are.
  static const double _inkMix = 0.62;
  static const int _inkAlpha = 225;

  final Map<String, TextPainter> _iconCache = {};
  final Map<String, TextPainter> _powerCache = {};

  static Color _tint(Color? owner) {
    if (owner == null) return ConqueraColors.ink.withAlpha(_inkAlpha);
    return Color.lerp(
      owner.withAlpha(255),
      ConqueraColors.neon ? ConqueraColors.onInk : ConqueraColors.ink,
      _inkMix,
    )!
        .withAlpha(_inkAlpha);
  }

  /// Text is laid out once at this size and scaled when painted, so zooming
  /// never has to lay it out again.
  static const double _layoutSize = 48;

  TextPainter _iconPainter(IconData icon, Color color) {
    final key = '${icon.codePoint}|${color.hashCode}';
    return _iconCache.putIfAbsent(key, () {
      return TextPainter(
        text: TextSpan(
          text: String.fromCharCode(icon.codePoint),
          style: TextStyle(
            fontSize: _layoutSize,
            fontFamily: icon.fontFamily,
            package: icon.fontPackage,
            color: color,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    });
  }

  TextPainter _powerPainter(
    int power,
    int? navy,
    Color color, {
    bool skull = false,
  }) {
    final key =
        '$power|$navy|$skull|${color.hashCode}';
    return _powerCache.putIfAbsent(key, () {
      final style = ConqueraText.label.copyWith(
        fontSize: _layoutSize,
        letterSpacing: 0,
        fontWeight: FontWeight.w600,
        color: color,
      );
      return TextPainter(
        text: TextSpan(
          text: skull ? '\u{1F480}' : '$power',
          style: style,
          children: [
            if (navy != null) ...[
              TextSpan(text: '/'),
              // The navy number is blue; it keeps the badge's fade.
              TextSpan(
                text: '$navy',
                style: style.copyWith(
                  color: GameRules.navyColor.withAlpha(color.alpha),
                ),
              ),
            ],
          ],
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    });
  }

  /// Width of one world in map units. When set, the layer is drawn twice
  /// side by side so the map can wrap around horizontally.
  final double wrapWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final copies = wrapWidth > 0 ? 2 : 1;
    for (var i = 0; i < copies; i++) {
      canvas.save();
      canvas.translate(i * wrapWidth, 0);
      _paintOnce(canvas, i * wrapWidth);
      canvas.restore();
    }
  }

  /// 0 (hidden) to 1 (fully visible), eased, in [_powerFadeSteps] steps.
  double _powerOpacity(double scale) {
    final from = powerMinScale * _powerFadeStart;
    if (scale <= from) return 0;
    if (scale >= powerMinScale) return 1;
    final t = (scale - from) / (powerMinScale - from);
    final eased = t * t * (3 - 2 * t);
    return (eased * _powerFadeSteps).round() / _powerFadeSteps;
  }

  void _paintOnce(Canvas canvas, double shift) {
    final m = transform.value;
    final scale = m.getMaxScaleOnAxis();
    if (scale <= 0) return;
    final view = Rect.fromLTWH(
      -m.storage[12] / scale - shift,
      -m.storage[13] / scale,
      viewport.width / scale,
      viewport.height / scale,
    ).inflate(max(iconSize, powerSize) * 3);
    final powerOpacity = _powerOpacity(scale);
    final showPower = powerOpacity > 0;

    for (final badge in badges) {
      if (!view.contains(badge.anchor)) continue;
      final color =
          badge.light ? Colors.white.withAlpha(255) : _tint(badge.color);

      // Sized to the province, capped at the normal size.
      final icon = badge.icon;
      final iconMapSize =
          min(iconSize, max(badge.extent * _iconShare, _tinyIconPx / scale));
      final iconFits = icon != null;

      final powerMapSize =
          min(powerSize, max(badge.extent * _powerShare, _tinyPowerPx / scale));
      final showNumber =
          showPower && (badge.power > 0 || badge.navy != null || badge.skull);

      canvas.save();
      canvas.translate(badge.anchor.dx, badge.anchor.dy);
      final faded = badge.opacity < 1;
      if (faded) {
        canvas.saveLayer(
          null,
          Paint()..color = Color.fromRGBO(255, 255, 255, badge.opacity),
        );
      }

      if (icon != null) {
        final painter = _iconPainter(icon, color);
        canvas.save();
        canvas.scale(iconMapSize / _layoutSize);
        painter.paint(
          canvas,
          Offset(-painter.width / 2, -painter.height / 2),
        );
        canvas.restore();
      }

      if (showNumber) {
        final numberColor = color.withAlpha((_inkAlpha * powerOpacity).round());
        final painter = _powerPainter(
          badge.power,
          badge.navy,
          numberColor,
          skull: badge.skull,
        );
        // Under the icon, or centred when there's no icon to sit under.
        final k = powerMapSize / _layoutSize;
        final top = iconFits ? iconMapSize / 2 : -painter.height * k / 2;
        canvas.save();
        canvas.translate(0, top);
        canvas.scale(k);
        painter.paint(canvas, Offset(-painter.width / 2, 0));
        canvas.restore();
      }

      if (faded) canvas.restore();
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant BadgePainter oldDelegate) {
    return !listEquals(oldDelegate.badges, badges) ||
        oldDelegate.viewport != viewport ||
        oldDelegate.powerMinScale != powerMinScale ||
        oldDelegate.iconSize != iconSize ||
        oldDelegate.powerSize != powerSize ||
        oldDelegate.wrapWidth != wrapWidth ||
        !identical(oldDelegate.transform, transform);
  }
}

/// Two looks, depending on [edgeColor]:
///
///  * null (a radar): the whole map is dimmed except a sharp-edged circle for
///    each entry of [circles] (centre, radius). Nothing is drawn at
///    [progress] 0; the circles open up while the map dims.
///  * set (a missile silo / naval base): no dimming. A soft ring in
///    [edgeColor] that grows outward from each centre to its full radius.
///
/// Circles are drawn for every copy of the world, so they wrap around the
/// map edge.
/// A directional radar's beam: centre, radius and the angle it looks at.
typedef RadarCone = (Offset, double, double);

/// Is [point] inside the beam [cone] on a map [wrapWidth] wide?
bool coneContains(RadarCone cone, Offset point, double wrapWidth) {
  final (centre, radius, angle) = cone;
  var dx = point.dx - centre.dx;
  if (wrapWidth > 0) dx -= wrapWidth * (dx / wrapWidth).round();
  final dy = point.dy - centre.dy;
  if (dx * dx + dy * dy > radius * radius) return false;
  var off = (atan2(dy, dx) - angle) % (2 * pi);
  if (off > pi) off = 2 * pi - off;
  return off <= GameRules.sectorSweep / 2;
}

class RadarPainter extends CustomPainter {
  final List<(Offset, double)> circles;

  /// Beams lit together with the radar circles.
  final List<RadarCone> cones;

  /// When set, the ring look is used (a missile silo's range is red).
  final Color? edgeColor;

  /// 0..1, already eased.
  final double progress;
  final double wrapWidth;

  /// Set for a sonar: only the water its beams reach is swept into view.
  final List<SonarBeam>? beams;

  static const int _dimAlpha = 140;

  RadarPainter({
    required this.circles,
    required this.progress,
    this.cones = const [],
    this.edgeColor,
    this.wrapWidth = 0,
    this.beams,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if ((circles.isEmpty && cones.isEmpty) || progress <= 0) return;
    final offsets = wrapWidth > 0 ? [0.0, wrapWidth, wrapWidth * 2] : [0.0];

    final edge = edgeColor;
    if (edge != null) {
      // Missile / navy range: only its own ring, growing from the centre.
      final fade = min(1.0, progress * 1.6);
      for (final (c, full) in circles) {
        if (full <= 0) continue;
        final radius = full * progress;
        for (final dx in offsets) {
          final center = Offset(c.dx + dx, c.dy);
          canvas.drawCircle(
            center,
            radius,
            Paint()
              ..style = PaintingStyle.fill
              ..isAntiAlias = true
              ..color = edge.withAlpha((34 * fade).round()),
          );
          canvas.drawCircle(
            center,
            radius,
            Paint()
              ..style = PaintingStyle.stroke
              ..isAntiAlias = true
              ..strokeWidth = full * 0.012
              ..color = edge.withAlpha((255 * fade).round()),
          );
        }
      }
      return;
    }

    final lit = beams;
    if (lit != null) {
      _paintSonar(canvas, size, offsets, lit);
      return;
    }

    // Radar: dim everything outside the circles.
    final grow = 1 + (1 - progress) * 0.6;
    // Dim well past the scene too, so the sea strip below / beside the map
    // (inside the viewport) is darkened as well.
    final area = (Offset.zero & size).inflate(size.longestSide * 4);
    canvas.saveLayer(area, Paint());
    canvas.drawRect(
      area,
      Paint()..color = Colors.black.withAlpha((_dimAlpha * progress).round()),
    );
    final hole = Paint()
      ..blendMode = BlendMode.dstOut
      ..isAntiAlias = true
      ..color = Colors.black;
    for (final (c, radius) in circles) {
      if (radius <= 0) continue;
      for (final dx in offsets) {
        canvas.drawCircle(Offset(c.dx + dx, c.dy), radius * grow, hole);
      }
    }
    for (final (c, radius, angle) in cones) {
      for (final dx in offsets) {
        final center = Offset(c.dx + dx, c.dy);
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius * grow),
          angle - GameRules.sectorSweep / 2,
          GameRules.sectorSweep,
          true,
          hole,
        );
      }
    }
    canvas.restore();
  }

  void _paintSonar(
      Canvas canvas, Size size, List<double> offsets, List<SonarBeam> lit) {
    final area = (Offset.zero & size).inflate(size.longestSide * 4);
    canvas.saveLayer(area, Paint());
    canvas.drawRect(
      area,
      Paint()
        ..color = Colors.black
            .withAlpha((_dimAlpha * min(1.0, progress * 4)).round()),
    );
    // The light turns once around each sonar, starting at the top.
    final hole = Paint()
      ..blendMode = BlendMode.dstOut
      ..isAntiAlias = true
      ..color = Colors.black;
    for (final beam in lit) {
      for (final dx in offsets) {
        final shift = Offset(dx, 0);
        canvas.save();
        if (progress < 1) {
          final hub = beam.hub + shift;
          canvas.clipPath(Path()
            ..moveTo(hub.dx, hub.dy)
            ..arcTo(Rect.fromCircle(center: hub, radius: beam.extent * 1.1),
                -pi / 2, 2 * pi * progress, false)
            ..close());
        }
        canvas.drawPath(beam.area.shift(shift), hole);
        canvas.restore();
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant RadarPainter old) =>
      !listEquals(old.circles, circles) ||
      !listEquals(old.cones, cones) ||
      old.edgeColor != edgeColor ||
      old.progress != progress ||
      old.wrapWidth != wrapWidth ||
      !listEquals(old.beams, beams);
}

/// A bombed territory: [path] flashes red and shakes, then settles.
/// [progress] runs 0..1.
class BombPainter extends CustomPainter {
  final Path path;
  final double progress;
  final double wrapWidth;

  BombPainter({
    required this.path,
    required this.progress,
    this.wrapWidth = 0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0 || progress >= 1) return;
    final decay = 1 - progress;
    final bounds = path.getBounds();
    final amp = (bounds.shortestSide * 0.05).clamp(1.0, 8.0).toDouble();
    final shakeX = sin(progress * pi * 14) * amp * decay;
    final shakeY = cos(progress * pi * 11) * amp * 0.6 * decay;
    final pulse = 0.55 + 0.45 * cos(progress * pi * 6);
    final alpha =
        (190 * pow(decay, 0.7) * pulse).clamp(0, 255).round();

    final copies = wrapWidth > 0 ? [0.0, wrapWidth] : [0.0];
    for (final dx in copies) {
      canvas.save();
      canvas.translate(dx + shakeX, shakeY);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.fill
          ..isAntiAlias = true
          ..color = ConqueraColors.danger.withAlpha(alpha),
      );
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..isAntiAlias = true
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = max(0.5, amp * 0.3)
          ..color = ConqueraColors.danger
              .withAlpha((alpha * 1.3).clamp(0, 255).round()),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant BombPainter old) =>
      old.progress != progress ||
      !identical(old.path, path) ||
      old.wrapWidth != wrapWidth;
}

/// The dome's protection, shown when a dome is selected: the dome's own
/// territory and every bordering territory its owner holds get a bluish
/// tint with a soft glowing edge, at a constant on-screen thickness.
class ShieldPainter extends CustomPainter {
  /// The dome's own territory (drawn a little stronger).
  final Path? domePath;

  /// The bordering territories it covers.
  final List<Path> paths;
  final double scale;
  final double wrapWidth;

  static const Color _shield = Color(0xFF4DA3FF);

  ShieldPainter({
    required this.domePath,
    required this.paths,
    required this.scale,
    this.wrapWidth = 0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final dome = domePath;
    if (dome == null || scale <= 0) return;

    Paint fill(int alpha) => Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true
      ..color = _shield.withAlpha(alpha);
    Paint line(int alpha, double px) => Paint()
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..color = _shield.withAlpha(alpha)
      ..strokeWidth = px / scale;

    final copies = wrapWidth > 0 ? 2 : 1;
    for (var i = 0; i < copies; i++) {
      canvas.save();
      canvas.translate(i * wrapWidth, 0);
      for (final p in paths) {
        canvas.drawPath(p, fill(60));
        canvas.drawPath(p, line(70, 7)); // soft glow
        canvas.drawPath(p, line(220, 1.8));
      }
      canvas.drawPath(dome, fill(105));
      canvas.drawPath(dome, line(90, 9));
      canvas.drawPath(dome, line(255, 2.4));
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant ShieldPainter old) =>
      !identical(old.domePath, domePath) ||
      !listEquals(old.paths, paths) ||
      old.scale != scale ||
      old.wrapWidth != wrapWidth;
}