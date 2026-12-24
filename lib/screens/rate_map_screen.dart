import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config/building_overrides.dart';
import '../config/game_rules.dart';
import '../config/world_maps.dart';
import '../models/province.dart';
import '../painters/map_painter.dart';
import '../state/map_controller.dart';
import '../theme/conquera_theme.dart';
import '../widgets/map_viewport.dart';

/// The buildings the rate map can show, in the order of the admin page.
const List<BuildingDef> _resources = [
  GameRules.goldMine,
  GameRules.fishingHarbor,
  GameRules.offshoreRig,
  GameRules.oilField,
  GameRules.diamondMine,
  GameRules.uraniumMine,
  GameRules.silverMine,
  GameRules.highAltitudeRadar,
];

// The dark palette of the admin page (conquera.html), whatever theme the rest
// of the game is in.
const Color _bg = Color(0xFF0D1117);
const Color _panel = Color(0xFF161B22);
const Color _line = Color(0xFF262D36);
const Color _text = Color(0xFFE6EDF3);
const Color _muted = Color(0xFF8B949E);
const Color _accent = Color(0xFF58A6FF);
const Color _sea = Color(0xFF0A0F14);
const Color _land = Color(0xFF232A33);
const Color _brass = Color(0xFFD9A94A);

/// Colour-only changes to the game's hollow button.
ButtonStyle _hollow(Color color) => OutlinedButton.styleFrom(
      foregroundColor: color,
      side: BorderSide(color: color),
    );

TextStyle get _label => ConqueraText.label.copyWith(color: _muted);
TextStyle get _value => ConqueraText.value.copyWith(color: _text);
TextStyle get _name => ConqueraText.name.copyWith(color: _text);
TextStyle get _figure =>
    ConqueraText.figure.copyWith(fontSize: 16, color: _text);

/// Names of the famous high altitude outposts. Every other territory that can
/// build the radar is just "High terrain".
const Map<String, String> _landmarks = {
  'US-ALASKA': 'Denali',
  'CA-BRITISHCOLUMBIA': 'Canadian Rockies',
  'US-COLORADO': 'Colorado Rockies',
  'US-HAWAII': 'Mauna Kea',
  'MX-PUEBLA': 'Popocatépetl',
  'PE': 'Peruvian Andes',
  'AR-MENDOZA': 'Aconcagua',
  'IS-SOUTHERN': 'Icelandic glaciers',
  'NO-WEST': 'Norwegian fjords',
  'CH': 'Swiss Alps',
  'GE': 'Caucasus',
  'MA': 'Atlas Mountains',
  'ET': 'Ethiopian Highlands',
  'TZ': 'Kilimanjaro',
  'LS': 'Drakensberg',
  'YE': 'Yemeni Highlands',
  'KG': 'Tian Shan',
  'NP': 'Everest',
  'JP-CHUBU': 'Mount Fuji and Japanese Alps',
  'RU-KAMCHATKA': 'Kamchatka volcanoes',
  'ID-PAPUA': 'Puncak Jaya',
  'NZ': 'Southern Alps',
  'AF': 'Hindu Kush',
  'AT': 'Austrian Alps',
  'BO': 'Bolivian Altiplano',
  'BT': 'Bhutan Himalaya',
  'CL': 'Chilean Andes',
  'CN-TIBET': 'Tibetan Plateau',
  'IN-LADAKH': 'Ladakh Himalaya',
  'PK-KHYBERANDGILGIT': 'Karakoram (K2)',
  'TJ': 'Pamirs',
};

String _landmarkOf(String id) => _landmarks[id] ?? 'High terrain';

/// True for buildings that earn gold (everything here but the radar).
bool _earns(BuildingDef b) => b.goldPerSec > 0;

/// Gold per hour of [b] in territory [id], before upkeep.
double _perHour(BuildingDef b, String id) => b.incomeFor(0, id) * 3600;

String _gold(double v) => '${v.toStringAsFixed(2)}/hr';

/// Blue (lowest) to red (highest), [t] in 0..1.
Color _heat(double t) =>
    HSLColor.fromAHSL(1, 215 - 215 * t.clamp(0.0, 1.0), 0.7, 0.45).toColor();

/// Everything about one resource across the whole map.
class _Layer {
  /// Territories that can build it, best first.
  final List<Province> ranked;
  final Map<String, Color> colors;

  /// Map label per territory (gold per hour). Empty for the radar.
  final Map<String, String> labels;
  final double min;
  final double max;

  const _Layer({
    required this.ranked,
    required this.colors,
    required this.labels,
    required this.min,
    required this.max,
  });

  factory _Layer.of(BuildingDef b, List<Province> provinces) {
    final rates = <String, double>{};
    final buildable = <Province>[];
    for (final p in provinces) {
      // None of these trade with neighbours, so the count doesn't matter.
      if (!GameRules.canBuildHere(b, p.id, neighbors: 1)) continue;
      buildable.add(p);
      rates[p.id] = _earns(b) ? _perHour(b, p.id) : 0;
    }
    var lo = 0.0;
    var hi = 0.0;
    if (rates.isNotEmpty) {
      lo = rates.values.reduce(math.min);
      hi = rates.values.reduce(math.max);
    }
    buildable.sort((a, c) {
      final byRate = rates[c.id]!.compareTo(rates[a.id]!);
      return byRate != 0 ? byRate : a.name.compareTo(c.name);
    });
    return _Layer(
      ranked: buildable,
      colors: {
        for (final e in rates.entries)
          e.key: _heat(hi > lo ? (e.value - lo) / (hi - lo) : 0.5),
      },
      labels: _earns(b)
          ? {for (final e in rates.entries) e.key: e.value.toStringAsFixed(1)}
          : const {},
      min: lo,
      max: hi,
    );
  }
}

/// A read-only world map coloured by how much each territory would produce
/// with one building of the chosen kind. Tap a territory to see every rate.
class RateMapScreen extends StatefulWidget {
  const RateMapScreen({super.key});

  @override
  State<RateMapScreen> createState() => _RateMapScreenState();
}

class _RateMapScreenState extends State<RateMapScreen>
    with SingleTickerProviderStateMixin {
  static const double _tapSlop = 12;

  // The opening zoom matches the game map's (see MapScreen). Zooming out
  // stops at [_minZoomTighten] times the zoom where the map fills the screen
  // (higher = you can't zoom out as far); zooming in goes far enough for the
  // smallest islands.
  static const double _minZoomTighten = 2;
  static const double _homeTighten = 2.3;
  static const double _maxZoomIn = 60;
  static const double _africaPadding = 0.04;
  static const Set<String> _africaIds = {
    'DZ', 'AO', 'BJ', 'BW', 'BF', 'BI', 'CM', 'CF', 'TD', 'CG', 'CD', 'CI',
    'DJ', 'EG', 'GQ', 'ER', 'SZ', 'ET', 'GA', 'GM', 'GH', 'GN', 'GW', 'KE',
    'LS', 'LR', 'LY', 'MG', 'MW', 'ML', 'MR', 'MA', 'MZ', 'NA', 'NE', 'NG',
    'RW', 'SN', 'SL', 'SO', 'ZA', 'SS', 'SD', 'TZ', 'TG', 'TN', 'UG', 'EH',
    'ZM', 'ZW',
  };

  Rect? _africa;

  final MapController _map = MapController();
  final MapCameraController _camera = MapCameraController();
  late final Future<void> _loading;

  late final AnimationController _fly = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 500),
  )..addListener(_onFlyTick);

  final Map<String, _Layer> _layers = {};
  final Map<String, GlobalKey> _chipKeys = {
    for (final b in _resources) b.id: GlobalKey(),
  };

  BuildingDef _resource = _resources.first;
  String? _selectedId;
  bool _showNumbers = false;

  Size _viewport = Size.zero;
  double _minScale = 1;
  double _maxScale = 16;
  double _homeScale = 1;
  double _top = 0;
  double _bottom = 0;
  bool _fitted = false;

  Offset? _down;
  int _pointers = 0;

  // Camera flight: centre and zoom at the start and the end.
  Offset _fromCentre = Offset.zero;
  Offset _toCentre = Offset.zero;
  double _fromScale = 1;
  double _toScale = 1;

  /// Screen height (share of the map area) a flight puts its target at. Above
  /// the middle, so the info card doesn't cover it.
  static const double _focusY = 0.35;

  @override
  void initState() {
    super.initState();
    final asset = BuildingOverrides.useV2 ? WorldMaps.v2 : WorldMaps.v1;
    _loading = _map.loadMap(asset).then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _fly.dispose();
    _camera.dispose();
    // Leaving before the map has loaded must not dispose it mid-load.
    _loading.whenComplete(_map.dispose);
    super.dispose();
  }

  _Layer get _layer => _layers.putIfAbsent(
        _resource.id,
        () => _Layer.of(_resource, _map.provinces),
      );

  // --- Camera ---------------------------------------------------------------

  /// Same vertical limits as the game map: Greenland to just past South
  /// America.
  void _findLimits() {
    final size = _map.mapSize;
    double? north;
    double? south;
    for (final p in _map.provinces) {
      final country = WorldMaps.countryOf(p.id);
      if (country == 'GL' && (north == null || p.bounds.top < north)) {
        north = p.bounds.top;
      }
      if ((country == 'AR' || country == 'CL') &&
          (south == null || p.bounds.bottom > south)) {
        south = p.bounds.bottom;
      }
    }
    _top = (north ?? 0) - size.height * 0.01;
    _bottom = (south ?? size.height) + size.height * 0.03;
  }

  /// Bounding box of Africa (padded), or null if it isn't on the map.
  Rect? _africaRect() {
    Rect? union;
    for (final p in _map.provinces) {
      if (!_africaIds.contains(WorldMaps.countryOf(p.id))) continue;
      union = union?.expandToInclude(p.bounds) ?? p.bounds;
    }
    if (union == null) return null;
    return union.inflate(math.max(union.width, union.height) * _africaPadding);
  }

  void _configureCamera(Size viewport) {
    if (_viewport == viewport) return;
    _viewport = viewport;
    _findLimits();
    final size = _map.mapSize;
    // The map fills the screen: no empty bands, one world at most.
    final fill = math.max(
      viewport.width / size.width,
      viewport.height / (_bottom - _top),
    );
    var base = fill;
    final africa = _africa ??= _africaRect();
    if (africa != null) {
      base = math.max(
        base,
        math.min(
          viewport.width / africa.width,
          viewport.height / africa.height,
        ),
      );
    }
    _homeScale = base * _homeTighten;
    _minScale = fill * _minZoomTighten;
    _maxScale = _homeScale * _maxZoomIn;
    _camera
      ..wrapWidth = size.width
      ..topLimit = _top
      ..bottomLimit = _bottom
      ..viewportWidth = viewport.width
      ..viewportHeight = viewport.height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_fitted) {
        _fitted = true;
        _showAfrica();
      } else {
        // Rotated or resized: keep the view legal.
        final m = _camera.value;
        final s = m.getMaxScaleOnAxis().clamp(_minScale, _maxScale).toDouble();
        _setCamera(s, m.storage[12], m.storage[13]);
      }
    });
  }

  void _setCamera(double scale, double dx, double dy) {
    _camera.value = Matrix4.identity()
      ..translate(dx, dy)
      ..scale(scale);
  }

  /// The opening view, centred on Africa like the game map.
  void _showAfrica() {
    final centre = _africa?.center ?? _map.mapSize.center(Offset.zero);
    _setCamera(
      _homeScale,
      _viewport.width / 2 - centre.dx * _homeScale,
      _viewport.height / 2 - centre.dy * _homeScale,
    );
  }

  void _flyTo(Province p) {
    if (_viewport.isEmpty) return;
    final m = _camera.value;
    _fromScale = m.getMaxScaleOnAxis();
    _fromCentre = Offset(
      (_viewport.width / 2 - m.storage[12]) / _fromScale,
      (_viewport.height * _focusY - m.storage[13]) / _fromScale,
    );
    final fit = math.min(
      _viewport.width / (p.bounds.width * 3),
      _viewport.height / (p.bounds.height * 4),
    );
    _toScale = fit.clamp(_homeScale, _homeScale * 3).toDouble();
    // The world is round: go the short way.
    final width = _map.mapSize.width;
    var x = p.anchor.dx;
    x -= width * ((x - _fromCentre.dx) / width).round();
    _toCentre = Offset(x, p.anchor.dy);
    _fly.forward(from: 0);
  }

  void _onFlyTick() {
    final t = Curves.easeInOutCubic.transform(_fly.value);
    final s = _fromScale + (_toScale - _fromScale) * t;
    final c = Offset.lerp(_fromCentre, _toCentre, t)!;
    _setCamera(
      s,
      _viewport.width / 2 - c.dx * s,
      _viewport.height * _focusY - c.dy * s,
    );
  }

  // --- Input ----------------------------------------------------------------

  void _onPointerDown(PointerDownEvent e) {
    _pointers++;
    // A second finger means a pinch, not a tap.
    _down = _pointers == 1 ? e.position : null;
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _pointers = math.max(0, _pointers - 1);
    _down = null;
  }

  void _onPointerUp(PointerUpEvent e) {
    _pointers = math.max(0, _pointers - 1);
    final start = _down;
    _down = null;
    if (start == null || (e.position - start).distance > _tapSlop) return;
    // The scene holds two copies of the world: fold the tap onto the first.
    final p = e.localPosition;
    final width = _map.mapSize.width;
    _map.selectAt(
      Offset(p.dx % width, p.dy),
      scale: _camera.value.getMaxScaleOnAxis(),
    );
    setState(() => _selectedId = _map.selectedProvinceId);
  }

  void _pick(BuildingDef b) {
    setState(() => _resource = b);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chip = _chipKeys[b.id]?.currentContext;
      if (chip == null) return;
      Scrollable.ensureVisible(
        chip,
        alignment: 0.5,
        duration: const Duration(milliseconds: 250),
      );
    });
  }

  Future<void> _openRanking() async {
    final layer = _layer;
    final resource = _resource;
    final id = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _panel,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
        side: BorderSide(color: _line),
      ),
      builder: (_) => _RankingSheet(resource: resource, layer: layer),
    );
    if (id == null || !mounted) return;
    final province = _map.provinceById(id);
    if (province == null) return;
    setState(() => _selectedId = id);
    _flyTo(province);
  }

  // --- Build ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final error = _map.loadError;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: _panel,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(),
              const Divider(height: 1, color: _line),
              if (error != null)
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(ConqueraSpace.lg),
                      child: Text(
                        'The map could not be loaded.\n$error',
                        textAlign: TextAlign.center,
                        style: _value,
                      ),
                    ),
                  ),
                )
              else if (!_map.isLoaded)
                const Expanded(
                  child: Center(
                    child: CircularProgressIndicator(color: _accent),
                  ),
                )
              else ...[
                _chips(),
                _legend(),
                const Divider(height: 1, color: _line),
                Expanded(child: _mapArea()),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() {
    final canRank = _map.isLoaded && _layer.ranked.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ConqueraSpace.sm,
        ConqueraSpace.sm,
        ConqueraSpace.md,
        ConqueraSpace.sm,
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.arrow_back, size: 20),
            color: _text,
          ),
          Expanded(
            child: Text(
              'Rate map',
              style: ConqueraText.title.copyWith(fontSize: 22, color: _text),
            ),
          ),
          if (canRank)
            OutlinedButton(
              onPressed: _openRanking,
              style: _hollow(_text),
              child: const Text('Ranking'),
            ),
        ],
      ),
    );
  }

  Widget _chips() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(
        ConqueraSpace.md,
        ConqueraSpace.xs,
        ConqueraSpace.sm,
        ConqueraSpace.xs,
      ),
      child: Row(
        children: [
          for (final b in _resources)
            Padding(
              key: _chipKeys[b.id],
              padding: const EdgeInsets.only(right: ConqueraSpace.sm),
              child: OutlinedButton.icon(
                onPressed: () => _pick(b),
                style: _hollow(b.id == _resource.id ? _accent : _text),
                icon: Icon(b.icon, size: 16),
                label: Text(b.name),
              ),
            ),
        ],
      ),
    );
  }

  /// The colour scale. Hidden when every territory earns the same.
  Widget _legend() {
    final layer = _layer;
    if (!_earns(_resource) || layer.max <= layer.min) {
      return const SizedBox(height: ConqueraSpace.xs);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ConqueraSpace.md,
        ConqueraSpace.xs,
        ConqueraSpace.md,
        ConqueraSpace.sm,
      ),
      child: Row(
        children: [
          Text(_gold(layer.min), style: _label),
          const SizedBox(width: ConqueraSpace.sm),
          Expanded(
            child: Container(
              height: 8,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                gradient: LinearGradient(
                  colors: [for (var i = 0; i <= 8; i++) _heat(i / 8)],
                ),
              ),
            ),
          ),
          const SizedBox(width: ConqueraSpace.sm),
          Text(_gold(layer.max), style: _label),
        ],
      ),
    );
  }

  /// Shows or hides the rate numbers on the map.
  Widget _numbersToggle() {
    return OutlinedButton(
      onPressed: () => setState(() => _showNumbers = !_showNumbers),
      // Filled, so it stays readable on top of the map.
      style: OutlinedButton.styleFrom(
        foregroundColor: _text,
        backgroundColor: _panel,
        side: const BorderSide(color: _text),
        minimumSize: const Size(40, 36),
        padding: EdgeInsets.zero,
      ),
      child: Icon(
        _showNumbers ? Icons.visibility : Icons.visibility_off,
        size: 18,
        semanticLabel: _showNumbers ? 'Hide numbers' : 'Show numbers',
      ),
    );
  }

  Widget _mapArea() {
    final selected =
        _selectedId == null ? null : _map.provinceById(_selectedId!);
    final layer = _layer;
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.biggest;
        _configureCamera(viewport);
        final size = _map.mapSize;
        final scene = Size(size.width * 2, size.height);

        return Stack(
          children: [
            Positioned.fill(
              child: ColoredBox(
                color: _sea,
                child: MapViewport(
                  controller: _camera,
                  contentSize: scene,
                  minScale: _minScale,
                  maxScale: _maxScale,
                  onInteractionStart: _fly.stop,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: _onPointerDown,
                    onPointerUp: _onPointerUp,
                    onPointerCancel: _onPointerCancel,
                    child: SizedBox(
                      width: scene.width,
                      height: scene.height,
                      child: Stack(
                        children: [
                          CachedMapLayer(
                            size: scene,
                            viewport: viewport,
                            transform: _camera,
                            painter: MapPainter(
                              provinces: _map.provinces,
                              ownerFillColors: layer.colors,
                              fillColor: _land,
                              strokeColor: _sea,
                              strokeWidth: 0.4,
                              wrapWidth: size.width,
                              glow: false,
                            ),
                          ),
                          IgnorePointer(
                            child: CustomPaint(
                              size: scene,
                              painter: _LabelPainter(
                                provinces: _map.provinces,
                                labels: _showNumbers ? layer.labels : const {},
                                camera: _camera,
                                viewport: viewport,
                                wrapWidth: size.width,
                              ),
                            ),
                          ),
                          IgnorePointer(
                            child: CustomPaint(
                              size: scene,
                              painter: _OutlinePainter(
                                path: selected?.path,
                                camera: _camera,
                                wrapWidth: size.width,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: ConqueraSpace.sm,
              right: ConqueraSpace.sm,
              bottom: ConqueraSpace.sm,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // The radar has no numbers to show or hide.
                  if (_earns(_resource))
                    Align(
                      alignment: Alignment.centerLeft,
                      child: _numbersToggle(),
                    ),
                  if (selected != null)
                    _InfoCard(
                      province: selected,
                      current: _resource,
                      maxHeight: viewport.height * 0.45,
                      onPick: _pick,
                      onClose: () {
                        _map.clearSelection();
                        setState(() => _selectedId = null);
                      },
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Every rate of the tapped territory. Tapping a row colours the map by it.
class _InfoCard extends StatelessWidget {
  final Province province;
  final BuildingDef current;
  final double maxHeight;
  final ValueChanged<BuildingDef> onPick;
  final VoidCallback onClose;

  const _InfoCard({
    required this.province,
    required this.current,
    required this.maxHeight,
    required this.onPick,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final can = [
      for (final b in _resources)
        if (GameRules.canBuildHere(b, province.id, neighbors: 1)) b,
    ];

    return Material(
      color: _panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: _line),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: ConqueraSpace.md),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      province.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _name,
                    ),
                  ),
                  IconButton(
                    onPressed: onClose,
                    tooltip: 'Close',
                    icon: const Icon(Icons.close, size: 18),
                    color: _muted,
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: _line),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [for (final b in can) _row(b)],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildingDef b) {
    final active = b.id == current.id;
    final multiplier = BuildingOverrides.rateOf(b.id, province.id);
    return InkWell(
      onTap: () => onPick(b),
      child: ColoredBox(
        color: active
            ? _accent.withAlpha(36)
            : Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: ConqueraSpace.md,
            vertical: ConqueraSpace.sm,
          ),
          child: Row(
            children: [
              Icon(b.icon, size: 16, color: _muted),
              const SizedBox(width: ConqueraSpace.sm),
              Expanded(child: Text(b.name, style: _value)),
              const SizedBox(width: ConqueraSpace.sm),
              if (_earns(b)) ...[
                Text(
                  '×${multiplier.toStringAsFixed(2)}',
                  style: _label,
                ),
                const SizedBox(width: ConqueraSpace.sm),
                Text(
                  _gold(_perHour(b, province.id)),
                  style: _figure,
                ),
              ] else
                Flexible(
                  child: Text(
                    _landmarkOf(province.id),
                    textAlign: TextAlign.right,
                    style: _label,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// All territories that can build the resource, best first. Pops the id of
/// the one that was tapped.
class _RankingSheet extends StatelessWidget {
  final BuildingDef resource;
  final _Layer layer;

  const _RankingSheet({required this.resource, required this.layer});

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      builder: (context, scroll) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.only(top: ConqueraSpace.sm),
              decoration: BoxDecoration(
                color: _line,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              ConqueraSpace.md,
              ConqueraSpace.sm,
              ConqueraSpace.sm,
              ConqueraSpace.sm,
            ),
            child: Row(
              children: [
                Icon(resource.icon, size: 22, color: _accent),
                const SizedBox(width: ConqueraSpace.sm),
                Expanded(child: Text(resource.name, style: _name)),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  tooltip: 'Close',
                  icon: const Icon(Icons.close, size: 18),
                  color: _muted,
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: _line),
          Expanded(
            child: ListView.separated(
              controller: scroll,
              padding: const EdgeInsets.all(ConqueraSpace.sm),
              itemCount: layer.ranked.length,
              separatorBuilder: (_, __) => const SizedBox(height: 6),
              itemBuilder: (context, i) => _row(context, i),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, int i) {
    final p = layer.ranked[i];
    final earns = _earns(resource);
    final rate = earns ? _perHour(resource, p.id) : 0.0;
    final top = earns && i < 3 && layer.max > layer.min;
    final radius = BorderRadius.circular(8);
    return Material(
      color: _bg,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: top ? _brass.withAlpha(140) : _line),
      ),
      child: InkWell(
        borderRadius: radius,
        onTap: () => Navigator.of(context).pop(p.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 10,
          ),
          child: Row(
            children: [
              SizedBox(
                width: 36,
                child: Text(
                  '${i + 1}',
                  style: _figure.copyWith(color: top ? _brass : _muted),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _value,
                    ),
                    if (earns) ...[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: layer.max > 0 ? rate / layer.max : 0,
                          minHeight: 4,
                          backgroundColor: _line,
                          color: layer.colors[p.id],
                        ),
                      ),
                    ] else
                      Text(_landmarkOf(p.id), style: _label),
                  ],
                ),
              ),
              if (earns) ...[
                const SizedBox(width: ConqueraSpace.md),
                Text(_gold(rate), style: _figure),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// White outline around the tapped territory, same width at every zoom.
class _OutlinePainter extends CustomPainter {
  final Path? path;
  final TransformationController camera;
  final double wrapWidth;

  _OutlinePainter({
    required this.path,
    required this.camera,
    required this.wrapWidth,
  }) : super(repaint: camera);

  @override
  void paint(Canvas canvas, Size size) {
    final outline = path;
    final s = camera.value.getMaxScaleOnAxis();
    if (outline == null || s <= 0) return;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 2 / s
      ..color = Colors.white;
    canvas.drawPath(outline, paint);
    canvas.drawPath(outline.shift(Offset(wrapWidth, 0)), paint);
  }

  @override
  bool shouldRepaint(covariant _OutlinePainter old) =>
      !identical(old.path, path) || old.wrapWidth != wrapWidth;
}

/// Gold per hour written on the territories in bright white, at every zoom.
/// Where numbers would run into each other, the bigger territory keeps its
/// one; the others appear as there is room for them.
class _LabelPainter extends CustomPainter {
  final Map<String, String> labels;
  final TransformationController camera;
  final Size viewport;
  final double wrapWidth;

  /// Biggest territory first: the order in which numbers claim their space.
  final List<Province> _bySize;

  _LabelPainter({
    required List<Province> provinces,
    required this.labels,
    required this.camera,
    required this.viewport,
    required this.wrapWidth,
  })  : _bySize = [
          for (final p in provinces)
            if (labels.containsKey(p.id)) p,
        ]..sort(
            (a, b) => (b.bounds.width * b.bounds.height)
                .compareTo(a.bounds.width * a.bounds.height),
          ),
        super(repaint: camera);

  /// Number height on screen: grows with the territory between these two.
  static const double _minPx = 10;
  static const double _maxPx = 16;
  static const double _share = 0.3;

  /// Text is laid out once at this size and scaled when painted.
  static const double _layoutSize = 48;

  /// Laid-out text per label.
  final Map<String, TextPainter> _cache = {};

  @override
  void paint(Canvas canvas, Size size) {
    final m = camera.value;
    final s = m.getMaxScaleOnAxis();
    if (s <= 0) return;
    // A little beyond the screen, so numbers don't pop at the edges.
    final view = Rect.fromLTWH(
      -m.storage[12] / s,
      -m.storage[13] / s,
      viewport.width / s,
      viewport.height / s,
    ).inflate(40 / s);

    final taken = <Rect>[];
    for (final p in _bySize) {
      for (var copy = 0; copy < 2; copy++) {
        final at = p.anchor.translate(copy * wrapWidth, 0);
        if (!view.contains(at)) continue;
        final label = labels[p.id]!;
        final text = _cache.putIfAbsent(label, () => _layout(label));
        final extent = math.min(p.bounds.width, p.bounds.height);
        final px = (extent * s * _share).clamp(_minPx, _maxPx).toDouble();
        // Map units per laid-out pixel.
        final k = px / _layoutSize / s;
        final area = Rect.fromCenter(
          center: at,
          width: text.width * k,
          height: text.height * k,
        );
        if (taken.any(area.overlaps)) continue;
        taken.add(area);
        canvas.save();
        canvas.translate(at.dx, at.dy);
        canvas.scale(k);
        text.paint(canvas, Offset(-text.width / 2, -text.height / 2));
        canvas.restore();
      }
    }
  }

  TextPainter _layout(String label) => TextPainter(
        text: TextSpan(
          text: label,
          style: ConqueraText.label.copyWith(
            fontSize: _layoutSize,
            letterSpacing: 0,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            // Just enough edge to read on the yellow and green territories.
            shadows: [
              Shadow(
                blurRadius: 6,
                color: Colors.black.withAlpha(150),
              ),
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

  @override
  bool shouldRepaint(covariant _LabelPainter old) =>
      !identical(old.labels, labels) ||
      old.viewport != viewport ||
      old.wrapWidth != wrapWidth;
}