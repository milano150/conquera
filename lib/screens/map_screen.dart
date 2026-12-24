import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'loading_screen.dart';
import '../widgets/light_screens_observer.dart';
import '../config/world_maps.dart';

import '../services/sfx.dart';
import '../config/dev_session.dart';
import '../config/saved_world.dart';
import '../config/game_rules.dart';
import '../config/territory_types.dart';
import '../services/server_clock.dart';
import '../services/sonar_beam.dart';
import '../models/attack_result.dart';
import '../models/battle_event.dart';
import '../models/log_entry.dart';
import '../models/missile_event.dart';
import '../models/player_state.dart';
import '../models/province.dart';
import '../models/province_state.dart';
import '../painters/insurgency_mask_painter.dart';
import '../painters/insurgent_mark_painter.dart';
import '../painters/map_painter.dart';
import '../screens/how_to_play_screen.dart';
import '../services/spawn_candidates.dart';
import '../widgets/death_overlay.dart';
import '../screens/log_screen.dart';
import '../screens/income_screen.dart';
import '../screens/insurgent_income_screen.dart';
import '../screens/profile_screen.dart';
import '../screens/updates_screen.dart';
import '../services/firestore_service.dart';
import '../state/map_controller.dart';
import '../theme/conquera_theme.dart';
import '../widgets/loading_ring.dart';
import '../widgets/attack_dialog.dart';
import '../widgets/country_info_panel.dart';
import '../widgets/gold_amount.dart';
import '../widgets/insurgency_panel.dart';
import '../widgets/player_tag.dart';
import '../widgets/map_viewport.dart';
import '../widgets/navy_menu.dart';
import '../widgets/port_menu.dart';
import '../widgets/spy_menu.dart';
import '../widgets/export_menu.dart';
import '../widgets/radar_menu.dart';
import '../services/spy_service.dart';
import '../widgets/choke_menu.dart';
import '../config/chokepoints.dart';
import '../services/port_service.dart';
import '../painters/fleet_painter.dart';
import '../services/water_spot.dart';
import '../services/sea_reach.dart';
import '../widgets/notifications_dialog.dart';
import '../widgets/player_top_bar.dart';
import '../widgets/province_detail_dialog.dart';
import '../widgets/world_sidebar.dart';

/// Pannable, zoomable world map. Tap a country to outline it and open its
/// info panel; tap the ocean (or the close button) to clear. The panel's
/// "Manage" button opens the province window (build / reinforce).
///
/// [MapViewport] gives smooth pan/zoom (with a gliding fling), wraps the
/// world sideways and stops at the vertical limits. A [Listener] (not a
/// GestureDetector) does tap detection, because a nested tap recognizer
/// loses the gesture arena to the viewport's scale recognizer. The scene
/// holds two copies of the world, so [PointerEvent.localPosition] is folded
/// back onto the first copy before hit-testing.
///
/// The map is three layers: a static base (all countries), a badge layer
/// (building icons and power numbers) and a small selection overlay. Icons
/// and numbers have a fixed size on the map (they grow and shrink with it);
/// the selection outline keeps a constant on-screen thickness.
class MapScreen extends StatefulWidget {
  static const String defaultAssetPath = 'assets/maps/world.svg';

  /// The world (games/{gameId}) being played.
  final String gameId;

  /// A country to center the camera on at the start (the one the player just
  /// spawned in). Without it the camera centers on one of the player's own
  /// countries, or on Africa.
  final String? focusProvinceId;

  /// Fly in to the player's empire once the map opens (after a countdown).
  final bool introFlight;

  final String assetPath;

  /// Colors of the loading screen to keep up until the map is drawn; null
  /// shows no loader.
  final ({Color background, Color accent, Color track})? loader;

  const MapScreen({
    super.key,
    required this.gameId,
    this.focusProvinceId,
    this.introFlight = false,
    this.assetPath = defaultAssetPath,
    this.loader,
  });

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final MapController _controller = MapController();
  final MapCameraController _transform = MapCameraController();

  Offset? _pointerDown;
  static const double _tapSlop = 12.0; // screen pixels

  // Zoom limits. The most zoomed-out view is a part of Africa, so the world
  // feels big and small territories stay readable.
  static const double _maxScale = 16;

  /// How much closer than "Africa fills the screen" the zoom-out stops.
  /// Higher = you can't zoom out as far.
  static const double _zoomOutTighten = 2.3;

  /// The eye button never zooms in more than this many times the most
  /// zoomed-out view.
  static const double _eyeMaxZoom = 1.8;

  /// How far past Greenland's northern tip / South America's southern tip
  /// the view may go, as a share of the map height. The map wraps sideways
  /// (the earth is round) but not up and down.
  static const double _topMarginFrac = 0.01;
  static const double _bottomMarginFrac = 0.03;

  /// Extra room around Africa's bounding box at the zoomed-out limit.
  static const double _africaPadding = 0.04;

  /// Power numbers appear once the map is zoomed in to this many times the
  /// most zoomed-out view. Higher = you have to zoom in further.
  static const double _powerZoomFactor = 1.3;

  /// Building icons and power numbers have a fixed size in MAP units (they
  /// scale with the map like the countries do). These are how big they look
  /// on screen at the zoom where they are first visible.
  static const double _iconPxAtMinZoom = 20;
  static const double _powerPxAtPowerZoom = 18;

  /// Mainland Africa (ISO alpha-2). Far-off island nations (Cape Verde,
  /// Mauritius, Seychelles, Comoros, Sao Tome) are left out so they don't
  /// stretch the zoom-out limit.
  static const Set<String> _africaIds = {
    'DZ', 'AO', 'BJ', 'BW', 'BF', 'BI', 'CM', 'CF', 'TD', 'CG', 'CD', 'CI',
    'DJ', 'EG', 'GQ', 'ER', 'SZ', 'ET', 'GA', 'GM', 'GH', 'GN', 'GW', 'KE',
    'LS', 'LR', 'LY', 'MG', 'MW', 'ML', 'MR', 'MA', 'MZ', 'NA', 'NE', 'NG',
    'RW', 'SN', 'SL', 'SO', 'ZA', 'SS', 'SD', 'TZ', 'TG', 'TN', 'UG', 'EH',
    'ZM', 'ZW',
  };

  Rect? _africaRectCache;

  Size? _fittedFor; // viewport size the initial fit was computed for

  // Live game data. Notifiers (instead of plain fields) so the province
  // window can listen to the same data without opening its own streams.
  final FirestoreService _firestore = FirestoreService();
  late final String _uid = DevSession.uid;
  late final NotificationsController _notifs =
      NotificationsController(gameId: widget.gameId, uid: _uid);
  StreamSubscription<Map<String, ProvinceState>>? _provincesSub;
  StreamSubscription<Map<String, PlayerState>>? _playersSub;
  StreamSubscription<BattleEvent>? _eventsSub;
  StreamSubscription<MissileEvent>? _missilesSub;
  StreamSubscription<Map<String, dynamic>?>? _cooldownSub;

  // --- Log notification badge --------------------------------------------
  StreamSubscription<List<LogEntry>>? _logSub;
  List<LogEntry> _logEntries = const [];

  /// Log entries newer than this haven't been seen yet. Null until loaded
  /// from disk; saved per game + player so it survives closing the app.
  DateTime? _logSeenAt;

  String get _logSeenKey => 'logSeenAt_${widget.gameId}_$_uid';

  Future<void> _loadLogSeen() async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(_logSeenKey);
    if (ms != null) {
      _logSeenAt = DateTime.fromMillisecondsSinceEpoch(ms);
    } else {
      // First ever launch: nothing is unread yet. Save that moment too, or
      // every launch would start from "now" again and anything that
      // happened while the game was closed would count as already seen.
      final now = ServerClock.now();
      _logSeenAt = now;
      await prefs.setInt(_logSeenKey, now.millisecondsSinceEpoch);
    }
    _recountLog();
  }

  void _markLogSeen() {
    final now = ServerClock.now();
    _logSeenAt = now;
    SharedPreferences.getInstance()
        .then((p) => p.setInt(_logSeenKey, now.millisecondsSinceEpoch));
  }
  bool _logOpen = false;

  /// Whether the sidebar was opened onto the Log (the bottom-left button).
  bool _sidebarLog = false;

  /// The Log is on screen (full screen, or the sidebar preview).
  bool get _viewingLog => _logOpen || (_sidebarOpen && _sidebarLog);

  /// How many Log entries arrived since the Log was last open.
  final ValueNotifier<int> _unreadLog = ValueNotifier<int>(0);

  void _recountLog() {
    final seen = _logSeenAt;
    _unreadLog.value = (_viewingLog || seen == null)
        ? 0
        : _logEntries.where((e) => e.at != null && e.at!.isAfter(seen)).length;
  }
  final Set<String> _seenMissileIds = {};

  /// Attacks by other players waiting to be played on this map.
  final List<BattleEvent> _eventQueue = [];
  final Set<String> _seenEventIds = {};
  bool _drainingEvents = false;

  /// If true, the camera flies to other players' battles (which also takes
  /// the view away from the player while it moves). Off: other players'
  /// invasions play out where they are, and the player keeps their own view.
  /// Your own attacks still pan to their target.
  static const bool _cameraFollowsBattles = false;
  final ValueNotifier<Map<String, ProvinceState>> _provinceStates =
      ValueNotifier(const {});
  final ValueNotifier<Map<String, PlayerState>> _players =
      ValueNotifier(const {});

  /// True once both streams above have delivered their first data. The death
  /// screen waits for this, so a map that hasn't loaded yet never counts as
  /// "you own nothing".
  final ValueNotifier<bool> _dataReady = ValueNotifier(false);
  bool _provincesLoaded = false;
  bool _playersLoaded = false;

  /// How opaque an owner's color is over the land fill (0-255).
  static const int _ownerFillAlpha = 170;

  // --- Battle on the map -------------------------------------------------
  // After "Confirm attack" the dialog closes and the fight plays out here:
  // involved borders are outlined, then a sweep (win) or shake (loss) plays
  // and a pop-up names the territory.

  /// The battle being shown; null when none.
  BattleView? _battle;

  /// Colors forced on provinces while a battle plays, so the base layer
  /// doesn't flip to the new owner before the sweep reaches it.
  Map<String, Color> _colorOverrides = const {};

  /// Old owner's color, held for a province whose owner just changed in the
  /// live data, until its battle replay starts (or a timeout). Without it the
  /// map flashes the new owner's color before the sweep begins, because the
  /// province update arrives a moment before the battle event.
  final Map<String, Color> _graceColors = {};
  final Map<String, Timer> _graceTimers = {};

  void _holdFlippedOwners(
    Map<String, ProvinceState> before,
    Map<String, ProvinceState> after,
  ) {
    if (before.isEmpty) return;
    final players = _players.value;
    after.forEach((id, next) {
      final prevOwner = before[id]?.ownerId;
      final newOwner = next.ownerId;
      if (prevOwner == null) return;
      if (prevOwner == newOwner || newOwner == _uid) return;
      // My own abandon plays its own sweep.
      if (newOwner == null && prevOwner == _uid) return;
      final old = players[prevOwner];
      if (old == null) return;
      _graceColors[id] = old.color.withAlpha(_ownerFillAlpha);
      _graceTimers[id]?.cancel();
      _graceTimers[id] = Timer(const Duration(seconds: 8), () {
        _releaseGrace(id);
      });
    });
  }

  void _releaseGrace(String id) {
    _graceTimers.remove(id)?.cancel();
    if (_graceColors.remove(id) != null && mounted) {
      _provinceStates.value = Map.of(_provinceStates.value); // repaint
    }
  }

  /// Provinces the base layer skips (the battle layer draws them).
  Set<String> _hiddenIds = const {};

  /// Troop counts shown on the map while a battle or claim plays, so the
  /// new numbers (the split) only appear once the sweep has finished.
  /// Empty = show the live numbers. A province missing from a non-empty map
  /// shows 0 (e.g. the territory being claimed).
  Map<String, double> _frozenTroops = const {};

  /// Enemy power shown for a moment after a failed attack (province id ->
  /// troops left), then hidden again.
  Map<String, int> _revealedPower = const {};

  /// Drives how long the revealed power stays up and when it fades:
  /// [_revealHold] fully visible, then [_revealFade] fading out.
  static const Duration _revealHold = Duration(milliseconds: 2500);
  static const Duration _revealFade = Duration(milliseconds: 1000);
  late final AnimationController _revealCtl = AnimationController(
    vsync: this,
    duration: _revealHold + _revealFade,
  )..addListener(() {
      if (mounted && _revealedPower.isNotEmpty) setState(() {});
    });

  double get _revealOpacity {
    final holdShare =
        _revealHold.inMilliseconds / (_revealHold + _revealFade).inMilliseconds;
    final t = _revealCtl.value;
    if (t <= holdShare) return 1;
    return (1 - (t - holdShare) / (1 - holdShare)).clamp(0.0, 1.0);
  }

  Map<String, double> _snapshotTroops() => {
        for (final e in _provinceStates.value.entries) e.key: e.value.troops,
      };

  /// Pulse of the outlines (repeats while the battle is shown).
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );

  /// The sweep (win) or shake (loss), 0..1.
  late final AnimationController _fx = AnimationController(vsync: this);

  /// Dims the map outside the selected radar's range, 0..1.
  late final AnimationController _radarCtl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
    reverseDuration: const Duration(milliseconds: 350),
  );
  List<(Offset, double)> _radarCircles = const [];
  bool _radarOn = false;
  Color? _radarEdge;
  bool _radarSonar = false;
  bool _outSonar = false;

  /// Sonar beams already worked out (the land never moves).
  final Map<(Offset, double), SonarBeam> _beams = {};

  List<SonarBeam> _beamsFor(List<(Offset, double)> circles) => [
        for (final c in circles)
          _beams[c] ??= SonarBeam.cast(
            _controller.provinces.firstWhere((p) => p.anchor == c.$1).path,
            c.$1,
            c.$2,
            _isLand,
          ),
      ];

  bool _isLand(Offset point) {
    final width = _controller.mapSize.width;
    final p = width > 0 ? Offset(point.dx % width, point.dy) : point;
    final shapes = _shapes ??= [
      for (final s in _controller.provinces) (s.path.getBounds(), s.path),
    ];
    return shapes.any((s) => s.$1.contains(p) && s.$2.contains(p));
  }

  List<(Rect, Path)>? _shapes;

  /// Switching overlay kind (radar / silo / naval base) crossfades: the old
  /// overlay shrinks out on this controller while the new one grows in on
  /// [_radarCtl], at the same time.
  late final AnimationController _radarOutCtl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
    reverseDuration: const Duration(milliseconds: 350),
  );
  List<(Offset, double)> _outCircles = const [];
  List<RadarCone> _radarCones = const [];
  List<RadarCone> _outCones = const [];
  Color? _outEdge;

  /// The silo (province id) the player is aiming from; null = not aiming.
  String? _missileSiloId;

  /// The naval base (province id) the player is aiming its navy from.
  String? _navalBaseId;

  /// Runs only while a ship is moving; repaints the fleet layer alone.
  late final AnimationController _portFlow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );
  /// Moves the dashes along a fleet's route.
  late final AnimationController _routeFlow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );
  late final AnimationController _fleetAnim = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  /// Redraws when a fleet arrives or gets home (nothing is written then).
  Timer? _fleetTimer;

  // Spy networkers.
  final SpyService _spies = SpyService();
  Timer? _spyTimer;
  final Set<String> _catching = {};
  String _fleetPhases = '';
  final Map<String, Offset> _waterSpots = {};

  /// Land / water grid, built on first use.
  Future<SeaReach>? _seaReach;

  /// Sea routes by "base>target"; [_routing] holds those being worked out.
  final Map<String, List<Offset>> _routes = {};
  final Set<String> _routing = {};

  /// Territories the base being aimed from (or in the navy menu) can sail to.
  Set<String> _navalReach = const {};

  /// The territory currently shaking from a missile hit, if any.
  Path? _bomb;
  late final AnimationController _bombCtl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  /// The pop-up text, 0..1.
  late final AnimationController _popupAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  );
  _Popup? _popup;

  bool get _battleRunning => _battle != null;

  /// True while another player's attack on this player is queued or playing;
  /// drives the red alert at the bottom of the screen.
  bool _underAttack = false;
  String _alertDetail = '';

  /// The province named in the alert; tapping the alert pans to it.
  String? _alertTargetId;

  /// The X of the info bar hides the bar but keeps the province selected
  /// (so a silo's range stays visible). Tapping a province shows it again.
  bool _panelHidden = false;
  String? _panelSeenId;

  // --- Insurgency view ---------------------------------------------------
  // While the player hides in a foreign territory only that territory and its
  // neighbours are visible; everything else is black and the camera is
  // pinned to them.

  /// The hideout the view is currently set up for (null = normal view).
  String? _zoneHostId;

  /// The hideout and its neighbours, as provinces (the mask's holes).
  List<Province> _zoneProvinces = const [];

  /// Set once the camera has flown in: pins pan and zoom to this area.
  Rect? _zoneRect;

  /// Black mask opacity: fades in on entering, out on leaving.
  late final AnimationController _maskCtl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  /// True for the hideout and its neighbours while hiding as an insurgent.
  bool _inZone(String id) =>
      _zoneHostId != null && _zoneProvinces.any((p) => p.id == id);

  /// Last hideout state the insurgent's income was synced for.
  String? _insurgentSyncKey;

  /// Choosing a first hideout.
  bool _picking = false;
  bool _insurgencyBusy = false;

  /// The hideouts the view was last built for.
  String _zoneKey = '';

  /// Sweep of the stripes over a newly infiltrated territory.
  String? _spreadId;
  late final AnimationController _spreadCtl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  /// Last automatic overthrow attempt per player.
  final Map<String, DateTime> _autoTried = {};

  // --- Camera pan toward the war zone -----------------------------------
  /// Last viewport size, remembered so the camera can be moved from code.
  Size _viewport = Size.zero;
  late final AnimationController _cam = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 850),
  )..addListener(_applyCameraFrame);
  Offset _camFromFocus = Offset.zero;
  Offset _camToFocus = Offset.zero;
  double _camFromScale = 1;
  double _camToScale = 1;

  /// A target smaller than this on screen (longest side, px) makes the
  /// camera zoom in a little so the animation can actually be seen.
  static const double _minTargetPx = 70;

  // --- Loader ----------------------------------------------------------
  /// Completes when the map is ready to be seen.
  final Completer<void> _revealed = Completer<void>();
  double _loadProgress = 0.75;
  bool _loaderGone = false;

  /// Waits for the map, the world's data and the first camera fit to be on
  /// screen, then lets the loader fade out.
  Future<void> _awaitReady() async {
    if (widget.loader == null) {
      _revealed.complete();
      return;
    }
    const step = Duration(milliseconds: 50);
    // Gives up after 12 s so a dead connection can't trap the player.
    for (var i = 0; i < 240 && mounted; i++) {
      if (_controller.loadError != null) break;
      if (_controller.isLoaded && _dataReady.value && _fittedFor != null) {
        break;
      }
      await Future<void>.delayed(step);
    }
    if (!mounted) return;
    setState(() => _loadProgress = 1);
    // Time for the map to be painted and the bar to fill.
    await Future<void>.delayed(const Duration(milliseconds: 650));
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) _revealed.complete();
    if (mounted) setState(() {});
  }

  /// True once the app has been in the background.
  bool _wasAway = false;

  /// Coming back from the background reloads the world behind the loading
  /// screen, so the player never watches a stale map catch up.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _wasAway = true;
    } else if (state == AppLifecycleState.resumed && _wasAway && mounted) {
      _wasAway = false;
      Navigator.of(context).pushAndRemoveUntil(
        PageRouteBuilder<void>(
          settings: const RouteSettings(name: kLightRouteName),
          transitionDuration: Duration.zero,
          pageBuilder: (_, __, ___) =>
              LoadingScreen(gameId: widget.gameId, validate: true),
        ),
        (route) => route.isFirst,
      );
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _awaitReady();
    _maybeWelcome();
    _loadLogSeen();
    _notifs.start();
    _players.addListener(_onPlayersChanged);
    _controller.loadMap(widget.assetPath);
    _fleetTimer =
        Timer.periodic(const Duration(seconds: 1), (_) => _tickFleets());
    _spyTimer =
        Timer.periodic(const Duration(seconds: 1), (_) {
      _tickSpies();
      _tickInsurgencies();
    });

    _provincesSub = _firestore
        .watchProvinces(gameId: widget.gameId)
        .listen(
      (states) {
        _holdFlippedOwners(_provinceStates.value, states);
        _provinceStates.value = states;
        _provincesLoaded = true;
        _dataReady.value = _playersLoaded;
        _maybeSyncInsurgentIncome();
        _syncPorts(states);
      },
      onError: (Object e) => debugPrint('Provinces stream error: $e'),
    );
    _playersSub = _firestore
        .watchPlayers(gameId: widget.gameId)
        .listen(
      (players) {
        _players.value = players;
        _playersLoaded = true;
        _dataReady.value = _provincesLoaded;
      },
      onError: (Object e) => debugPrint('Players stream error: $e'),
    );
    _eventsSub = _firestore.watchBattleEvents(gameId: widget.gameId).listen(
      _onBattleEvent,
      onError: (Object e) => debugPrint('Battle events stream error: $e'),
    );
    _missilesSub = _firestore.watchMissileEvents(gameId: widget.gameId).listen(
      _onMissileEvent,
      onError: (Object e) => debugPrint('Missile events stream error: $e'),
    );
    // The world's prices and cooldowns (set from the admin page) apply live.
    _cooldownSub = _firestore.watchWorldDoc(gameId: widget.gameId).listen(
      (world) {
        GameRules.applyWorldConfig(world);
        if (mounted) setState(() {});
      },
      onError: (Object e) => debugPrint('World settings stream error: $e'),
    );
    _logSub = _firestore.watchLog(gameId: widget.gameId, limit: 30).listen(
      (list) {
        _logEntries = list;
        if (_viewingLog) _markLogSeen();
        _recountLog();
      },
      onError: (Object e) => debugPrint('Log badge stream error: $e'),
    );
  }

  // --- Welcome message -------------------------------------------------

  /// The new player's territory while the welcome box is showing.
  String? _welcomeAt;

  String get _welcomeKey => 'welcome_${widget.gameId}_$_uid';

  Future<void> _maybeWelcome() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_welcomeKey) ?? false)) return;
    await _revealed.future;
    // Let the camera fly in first.
    await Future<void>.delayed(const Duration(milliseconds: 3500));
    for (var i = 0; i < 100 && mounted; i++) {
      for (final entry in _provinceStates.value.entries) {
        if (entry.value.ownerId == _uid) {
          setState(() => _welcomeAt = entry.key);
          return;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> _closeWelcome() async {
    setState(() => _welcomeAt = null);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_welcomeKey);
  }

  /// A message box pinned above the territory, following the camera.
  Widget _welcomeBox(Province target) {
    final mapWidth = _controller.mapSize.width;
    var x = target.anchor.dx;
    if (mapWidth > 0) {
      x -= mapWidth * ((x - _currentFocus().dx) / mapWidth).round();
    }
    final point = MatrixUtils.transformPoint(
        _transform.value, Offset(x, target.anchor.dy));
    return Stack(
      children: [
        Positioned(
          left: point.dx,
          top: point.dy - 14,
          child: FractionalTranslation(
            translation: const Offset(-0.5, -1),
            child: Container(
              width: 250,
              padding: const EdgeInsets.all(ConqueraSpace.md),
              decoration: BoxDecoration(
                color: ConqueraColors.surface,
                border: Border.all(color: ConqueraColors.divider),
                boxShadow: const [
                  BoxShadow(
                      color: Color(0x33000000),
                      blurRadius: 8,
                      offset: Offset(0, 2)),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Welcome to Conquera!',
                      textAlign: TextAlign.center, style: ConqueraText.name),
                  const SizedBox(height: ConqueraSpace.xs),
                  Text('Build a production building for your initial gold.',
                      textAlign: TextAlign.center, style: ConqueraText.value),
                  const SizedBox(height: ConqueraSpace.sm),
                  OutlinedButton(
                    onPressed: _closeWelcome,
                    child: const Text('Got it'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _players.removeListener(_onPlayersChanged);
    _maskCtl.dispose();
    _fleetTimer?.cancel();
    _spyTimer?.cancel();
    _fleetAnim.dispose();
    _portFlow.dispose();
    _routeFlow.dispose();
    _provincesSub?.cancel();
    _playersSub?.cancel();
    _eventsSub?.cancel();
    _missilesSub?.cancel();
    _logSub?.cancel();
    _cooldownSub?.cancel();
    GameRules.resetWorldConfig();
    for (final t in _graceTimers.values) {
      t.cancel();
    }
    _unreadLog.dispose();
    _notifs.dispose();
    _bombCtl.dispose();
    _provinceStates.dispose();
    _spreadCtl.dispose();
    _players.dispose();
    _dataReady.dispose();
    _controller.dispose();
    _transform.dispose();
    _pulse.dispose();
    _fx.dispose();
    _popupAnim.dispose();
    _cam.dispose();
    _revealCtl.dispose();
    _radarCtl.dispose();
    _radarOutCtl.dispose();
    super.dispose();
  }

  /// Bounding box of Africa (padded), or null if its countries aren't found.
  Rect? _africaRect() {
    final cached = _africaRectCache;
    if (cached != null) return cached;

    Rect? union;
    for (final province in _controller.provinces) {
      if (!_africaIds.contains(WorldMaps.countryOf(province.id))) continue;
      union = union == null
          ? province.bounds
          : union.expandToInclude(province.bounds);
    }
    if (union == null) return null;

    final pad = max(union.width, union.height) * _africaPadding;
    return _africaRectCache = union.inflate(pad);
  }

  /// Highest and lowest map y the camera may show: the northern tip of
  /// Greenland, and a little past the southern tip of South America.
  (double, double) _verticalLimits() {
    final box = _zoneRect;
    if (box != null) return (box.top, box.bottom);
    return _worldLimits();
  }

  (double, double)? _worldLimitsCache;

  (double, double) _worldLimits() {
    final cached = _worldLimitsCache;
    if (cached != null) return cached;
    final map = _controller.mapSize;
    double? north;
    double? south;
    for (final province in _controller.provinces) {
      final country = WorldMaps.countryOf(province.id);
      final bounds = province.bounds;
      if (country == 'GL' && (north == null || bounds.top < north)) {
        north = bounds.top;
      }
      if ((country == 'AR' || country == 'CL') &&
          (south == null || bounds.bottom > south)) {
        south = bounds.bottom;
      }
    }
    final top = (north ?? 0) - map.height * _topMarginFrac;
    final bottom = (south ?? map.height) + map.height * _bottomMarginFrac;
    if (_controller.provinces.isEmpty) return (top, bottom);
    return _worldLimitsCache = (top, bottom);
  }

  /// Gives the camera its rules for this viewport: wrap sideways, stay
  /// between the vertical limits.
  void _configureCamera(Size viewport) {
    final limits = _verticalLimits();
    final zone = _zoneRect;
    _transform
      ..wrapWidth = zone != null ? 0 : _controller.mapSize.width
      ..topLimit = limits.$1
      ..bottomLimit = limits.$2
      ..leftLimit = zone?.left
      ..rightLimit = zone?.right
      ..viewportHeight = viewport.height
      ..viewportWidth = viewport.width;
  }

  /// The most zoomed-out scale allowed: Africa fills the viewport, but
  /// never so far out that the view shows more than one world across or
  /// more than the allowed height.
  double _minScaleFor(Size viewport) {
    final map = _controller.mapSize;
    if (map.isEmpty || viewport.isEmpty) return 1.0;

    // Insurgency: can't zoom out past the hideout and its neighbours.
    final zone = _zoneRect;
    if (zone != null) {
      return min(viewport.width / zone.width, viewport.height / zone.height);
    }
    return _baseScaleFor(viewport);
  }

  /// The widest view of a small empire, and the free view without land.
  double _baseScaleFor(Size viewport) {
    final map = _controller.mapSize;
    if (map.isEmpty || viewport.isEmpty) return 1.0;

    final limits = _worldLimits();
    var scale = max(
      viewport.width / map.width,
      viewport.height / (limits.$2 - limits.$1),
    );
    final africa = _africaRect();
    if (africa != null) {
      scale = max(
        scale,
        min(viewport.width / africa.width, viewport.height / africa.height),
      );
    }
    return scale * _zoomOutTighten;
  }

  /// Starts at the zoomed-out limit, centered on Africa. Runs on first
  /// layout (and again if the window size changes).
  void _fitToViewport(Size viewport) {
    final map = _controller.mapSize;
    if (map.isEmpty || viewport.isEmpty) return;

    _configureCamera(viewport);
    final scale = _minScaleFor(viewport);

    // The first time, start zoomed out on Africa and then fly to the
    // player's land (see _openingFlight). Later refits stay on their land.
    final opening = !_openingFlightDone;
    final focus = _zoneRect?.center ??
        (opening ? null : _homePoint()) ??
        _africaRect()?.center ??
        map.center(Offset.zero);

    final dx = viewport.width / 2 - focus.dx * scale;
    final dy = viewport.height / 2 - focus.dy * scale;

    _transform.value = Matrix4.identity()
      ..translate(dx, dy)
      ..scale(scale);
    _fittedFor = viewport;
    if (opening) _openingFlight();
    // A returning insurgent: set up the hideout view once the map and the
    // screen size are known.
    WidgetsBinding.instance.addPostFrameCallback((_) => _onPlayersChanged());
  }

  bool _openingFlightDone = false;

  /// On entering the world: the eye button's pan and zoom to the player's
  /// land. Slower right after spawning.
  Future<void> _openingFlight() async {
    _openingFlightDone = true;
    await _revealed.future; // don't fly behind the loader
    if (!mounted) return;
    final spawned = widget.focusProvinceId != null || widget.introFlight;
    final id = widget.focusProvinceId;
    final target = id == null ? null : _controller.provinceById(id);
    if (target == null) {
      // Wait to learn which land is ours.
      for (var i = 0; i < 100 && mounted && !_dataReady.value; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await Future<void>.delayed(const Duration(milliseconds: 900));
      // Hiding insurgents get their own flight into the hideout.
      if (mounted &&
          _zoneHostId == null &&
          _players.value[_uid]?.insurgentIn == null) {
        await _zoomToEmpire(
          duration: Duration(milliseconds: spawned ? 3000 : 850),
        );
      }
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted) return;

    final side = max(target.bounds.longestSide, 1.0);
    final shortSide = min(_viewport.width, _viewport.height);
    // Zoom until the country fills roughly 40% of the screen.
    final wanted = (shortSide * 0.4) / side;

    final normal = _cam.duration;
    _cam.duration = const Duration(milliseconds: 3500);
    try {
      await _panTo(target.anchor, minScale: wanted);
    } finally {
      _cam.duration = normal;
    }
  }

  /// The middle of the player's land and the zoom that shows it. Null if
  /// they own nothing.
  (Offset, double)? _empireView() {
    final width = _controller.mapSize.width;
    final owned = <Province>[];
    for (final e in _provinceStates.value.entries) {
      if (e.value.ownerId != _uid) continue;
      final province = _controller.provinceById(e.key);
      if (province != null) owned.add(province);
    }
    if (owned.isEmpty || _viewport.isEmpty) return null;
    // Far-off outliers shouldn't drag the view away from the empire's heart.
    final main = _mainCluster(owned);

    // The world wraps: measure every territory from the first one, the
    // short way round.
    final refX = main.first.anchor.dx;
    var box = Rect.fromCircle(center: main.first.anchor, radius: 0);
    for (final p in main) {
      var x = p.anchor.dx;
      if (width > 0) x -= width * ((x - refX) / width).round();
      box = box.expandToInclude(
          Rect.fromCircle(center: Offset(x, p.anchor.dy), radius: 0));
    }

    final double fit;
    if (main.length == 1) {
      final side = max(main.first.bounds.longestSide, 1.0);
      fit = min(_viewport.width, _viewport.height) * 0.25 / side;
    } else {
      fit = min(
        _viewport.width * 0.5 / max(box.width, 1.0),
        _viewport.height * 0.4 / max(box.height, 1.0),
      );
    }
    final minZoom = _minScaleFor(_viewport);
    return (
      box.center,
      fit.clamp(minZoom * 1.15, minZoom * _eyeMaxZoom).toDouble(),
    );
  }

  /// The biggest group of territories that border each other or sit close
  /// together. Equal sizes are settled by total power.
  List<Province> _mainCluster(List<Province> owned) {
    final width = _controller.mapSize.width;
    final near = width * 0.06;
    bool linked(Province a, Province b) {
      if (_controller.neighborsOf(a.id).contains(b.id)) return true;
      var dx = (a.anchor.dx - b.anchor.dx).abs();
      if (width > 0) dx = min(dx, width - dx);
      final dy = a.anchor.dy - b.anchor.dy;
      return dx * dx + dy * dy <= near * near;
    }

    double power(List<Province> group) => group.fold(
        0, (sum, p) => sum + (_provinceStates.value[p.id]?.troops ?? 0));

    final left = List<Province>.of(owned);
    var best = <Province>[];
    while (left.isNotEmpty) {
      final group = [left.removeLast()];
      for (var i = 0; i < group.length; i++) {
        final found = left.where((p) => linked(group[i], p)).toList();
        group.addAll(found);
        left.removeWhere(found.contains);
      }
      if (group.length > best.length ||
          (group.length == best.length && power(group) > power(best))) {
        best = group;
      }
    }
    return best;
  }

  /// One smooth pan and zoom to the centre of the player's empire. Does
  /// nothing if the view is already there.
  Future<void> _zoomToEmpire({
    Duration duration = const Duration(milliseconds: 850),
  }) async {
    final view = _empireView();
    if (view == null) return;
    final (centre, scale) = view;
    if (_isShowing(centre, scale)) return;
    final normal = _cam.duration;
    _cam.duration = duration;
    try {
      await _flyCamera(centre, scale);
    } finally {
      _cam.duration = normal;
    }
  }

  /// True if the camera already shows [centre] at [scale].
  bool _isShowing(Offset centre, double scale) {
    final current = _transform.value.getMaxScaleOnAxis();
    if ((current / scale - 1).abs() > 0.01) return false;

    // Near the top or bottom of the map the camera can't centre exactly, so
    // compare with where it would actually stop.
    final (top, bottom) = _verticalLimits();
    final half = _viewport.height / (2 * scale);
    final y = top + half > bottom - half
        ? (top + bottom) / 2
        : centre.dy.clamp(top + half, bottom - half).toDouble();

    final focus = _currentFocus();
    final width = _controller.mapSize.width;
    var x = centre.dx;
    var dx = focus.dx - x;
    if (width > 0) dx -= width * (dx / width).round();
    // Within a few screen pixels counts as there.
    return Offset(dx, focus.dy - y).distance * scale < 4;
  }

  /// The eye button, top right: replays the opening zoom.
  Widget _viewButton() {
    return Positioned(
      top: ConqueraSpace.md,
      right: ConqueraSpace.md,
      child: Material(
        color: ConqueraColors.surface,
        elevation: 2,
        shadowColor: const Color(0x55000000),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: ConqueraColors.divider),
        ),
        child: InkWell(
          customBorder: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          onTap: _zoomToEmpire,
          child: SizedBox(
            width: NotificationsButton.size,
            height: NotificationsButton.size,
            child: Icon(Icons.visibility, size: 21, color: ConqueraColors.ink),
          ),
        ),
      ),
    );
  }

  /// After a respawn: fly to the new starting country.
  Future<void> _flyToTerritory(String id) async {
    final target = _controller.provinceById(id);
    if (target == null) return;
    final side = max(target.bounds.longestSide, 1.0);
    final shortSide = min(_viewport.width, _viewport.height);
    final wanted = (shortSide * 0.4) / side;

    final normal = _cam.duration;
    _cam.duration = const Duration(milliseconds: 2200);
    try {
      await _panTo(target.anchor, minScale: wanted);
    } finally {
      _cam.duration = normal;
    }
  }

  // --- Insurgency ---------------------------------------------------------

  /// Reacts to the player's insurgency state: enters the hideout view when
  /// they become an insurgent, leaves it when they overthrow (or die).
  void _onPlayersChanged() {
    if (!mounted || !_controller.isLoaded || _viewport.isEmpty) {
      _maybeSyncInsurgentIncome();
      return;
    }
    final hostId = _players.value[_uid]?.insurgentIn;
    final key = _players.value[_uid]?.insurgentZones.join(',') ?? '';
    if (hostId != _zoneHostId) {
      _zoneKey = key;
      if (hostId == null) {
        _leaveZone();
      } else {
        unawaited(_enterZone(hostId));
      }
    } else if (hostId != null && key != _zoneKey) {
      // Spread: widen the view to the new hideout and its neighbours.
      _zoneKey = key;
      final (provinces, rect) = _zoneOf();
      setState(() {
        _zoneProvinces = provinces;
        if (_zoneRect != null) _zoneRect = rect;
      });
      _configureCamera(_viewport);
    }
    _maybeSyncInsurgentIncome();
  }

  /// Keeps the insurgent's income in step with the buildings around.
  void _maybeSyncInsurgentIncome() {
    final zones = _players.value[_uid]?.insurgentZones ?? const <String>[];
    if (zones.isEmpty) {
      _insurgentSyncKey = null;
      return;
    }
    if (!_provincesLoaded || !_controller.isLoaded) return;
    final ids = {
      ...zones,
      for (final z in zones) ..._controller.neighborsOf(z),
    };
    final key = ids.map((id) {
      final s = _provinceStates.value[id];
      return '$id|${s?.ownerId}|${s?.buildingType}|${s?.buildingLevel}';
    }).join(';');
    if (key == _insurgentSyncKey) return;
    _insurgentSyncKey = key;
    _firestore
        .syncInsurgentIncome(
          gameId: widget.gameId,
          uid: _uid,
          neighborsOf: _controller.neighborsOf,
        )
        .catchError((Object e) => debugPrint('Insurgent income sync: $e'));
  }

  /// The hideouts and their neighbours, and the camera area around them.
  (List<Province>, Rect) _zoneOf() {
    final zones = _players.value[_uid]?.insurgentZones ?? const <String>[];
    final ids = {
      ...zones,
      for (final z in zones) ..._controller.neighborsOf(z),
    };
    final provinces = [
      for (final id in ids)
        if (_controller.provinceById(id) case final p?) p,
    ];
    var rect = provinces.first.bounds;
    for (final p in provinces) {
      rect = rect.expandToInclude(p.bounds);
    }
    rect = rect.inflate(max(rect.width, rect.height) * 0.06);
    // A lone island shouldn't zoom the camera in absurdly far.
    final minSide = _controller.mapSize.width * 0.12;
    if (rect.width < minSide) rect = rect.inflate((minSide - rect.width) / 2);
    if (rect.height < minSide * 0.6) {
      rect = Rect.fromCenter(
        center: rect.center,
        width: rect.width,
        height: minSide * 0.6,
      );
    }
    return (provinces, rect);
  }

  Future<void> _enterZone(String hostId) async {
    final host = _controller.provinceById(hostId);
    if (host == null) return;
    _zoneHostId = hostId;

    final (provinces, rect) = _zoneOf();

    _controller.clearSelection();
    setState(() => _zoneProvinces = provinces);
    unawaited(_maskCtl.forward(from: 0));

    // Smooth fly-in to the zone.
    final fit = min(_viewport.width / rect.width, _viewport.height / rect.height);
    final map = _controller.mapSize;
    final from = _currentFocus();
    var targetX = rect.center.dx;
    if (map.width > 0) {
      targetX -= map.width * ((targetX - from.dx) / map.width).round();
    }
    _camFromFocus = from;
    _camToFocus = Offset(targetX, rect.center.dy);
    _camFromScale = _transform.value.getMaxScaleOnAxis();
    _camToScale = fit;
    final normal = _cam.duration;
    _cam.duration = const Duration(milliseconds: 2400);
    try {
      await _cam.forward(from: 0);
    } finally {
      _cam.duration = normal;
    }
    if (!mounted || _zoneHostId != hostId) return;

    // Lock the camera to the zone. The world is drawn twice side by side, so
    // first slide the view onto the first copy (looks identical).
    setState(() => _zoneRect = rect);
    _configureCamera(_viewport);
    final m = _transform.value;
    final s = m.getMaxScaleOnAxis();
    final focusX = (_viewport.width / 2 - m.storage[12]) / s;
    final shift = map.width > 0 ? (focusX / map.width).floor() * map.width : 0.0;
    _transform.value = Matrix4.identity()
      ..translate(m.storage[12] + shift * s, m.storage[13])
      ..scale(s);
  }

  void _leaveZone() {
    _zoneHostId = null;
    _cam.stop(canceled: false);
    setState(() => _zoneRect = null);
    _maskCtl.reverse().whenComplete(() {
      if (mounted && _zoneHostId == null) {
        setState(() => _zoneProvinces = const []);
      }
    });
  }

  /// True when no country is free to respawn in.
  bool _mapFull() {
    for (final id in spawnCandidatesFor(_controller.provinces)) {
      if (_provinceStates.value[id]?.ownerId == null) return false;
    }
    return true;
  }

  /// "Respawn as insurgency": shows the map to tap a hideout on.
  Future<void> _openInsurgencyPicker() async {
    _controller.clearSelection();
    setState(() => _picking = true);
  }

  /// The bottom card while choosing where to rebel and while rebelling:
  /// the tapped territory and what can be done there.
  Widget _rebelCard() {
    return Positioned(
      left: ConqueraSpace.md,
      right: ConqueraSpace.md,
      bottom: ConqueraSpace.md,
      child: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListenableBuilder(
              listenable:
                  Listenable.merge([_controller, _provinceStates, _players]),
              builder: (context, _) {
                final province = _controller.selectedProvince;
                if (province == null && !_picking) {
                  return const SizedBox.shrink();
                }
                return Material(
                  color: ConqueraColors.surface,
                  elevation: 8,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: ConqueraColors.divider),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(ConqueraSpace.md),
                    child: province == null
                        ? Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Choose a territory to start a rebellion',
                                  style: ConqueraText.value,
                                ),
                              ),
                              IconButton(
                                onPressed: () =>
                                    setState(() => _picking = false),
                                icon: const Icon(Icons.close),
                              ),
                            ],
                          )
                        : _rebelDetails(province),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _rebelDetails(Province province) {
    const blue = Color(0xFF2563EB);
    final me = _players.value[_uid];
    final state = _provinceStates.value[province.id];
    final owner = _players.value[state?.ownerId];
    final zones = me?.insurgentZones ?? const <String>[];
    final held = zones.contains(province.id);
    final hasBuilding = state?.hasBuilding == true;

    final ready = me?.overthrowReadyAt;
    final full = zones.length >= GameRules.insurgencyMaxZones;

    Widget action(Widget label, VoidCallback? onPressed) => Padding(
          padding: const EdgeInsets.only(top: ConqueraSpace.md),
          child: OutlinedButton(
            onPressed: onPressed,
            style: OutlinedButton.styleFrom(
              foregroundColor: blue,
              side: BorderSide(
                color: onPressed == null ? ConqueraColors.divider : blue,
                width: 1.5,
              ),
              minimumSize: const Size.fromHeight(44),
            ),
            child: label,
          ),
        );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(province.name, style: ConqueraText.title),
            ),
            IconButton(
              onPressed: _controller.clearSelection,
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        PlayerTag(
          name: owner?.displayName ??
              (state?.ownerId == null ? 'Unclaimed' : 'Unknown player'),
          color: owner?.color,
          style: ConqueraText.value,
        ),
        if (_picking) ...[
          if (state?.ownerId != null && state?.ownerId != _uid)
            action(
              const Text('Spawn insurgency here'),
              () => _hideIn(province.id),
            ),
        ] else if (held) ...[
          if (!hasBuilding && province.id == me?.insurgentIn)
            action(
              const Text('Build'),
              () => _openInsurgentBuild(province.id),
            ),
        ] else
          // Ticks, so the cooldown counts down.
          StreamBuilder<void>(
            stream: Stream<void>.periodic(const Duration(seconds: 1)),
            builder: (context, _) {
              final left = ready?.difference(ServerClock.now());
              final locked =
                  full && (left == null || left > Duration.zero);
              return action(
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Expand'),
                    const SizedBox(width: ConqueraSpace.sm),
                    GoldAmount(
                      GameRules.insurgencyExpandCost,
                      faded: locked,
                    ),
                    if (locked && left != null)
                      Text('  ·  ${left.inHours}h '
                          '${left.inMinutes % 60}m ${left.inSeconds % 60}s'),
                  ],
                ),
                locked ? null : () => _expand(province),
              );
            },
          ),
      ],
    );
  }

  /// Runs an insurgency action and shows what went wrong, one at a time.
  Future<void> _insurgencyAction(Future<void> Function() action) async {
    if (_insurgencyBusy) return;
    _insurgencyBusy = true;
    try {
      await action();
    } on GameActionException catch (e) {
      if (mounted) _toast(e.message);
    } catch (e) {
      debugPrint('Insurgency: $e');
      if (mounted) _toast('Something went wrong. Try again.');
    } finally {
      _insurgencyBusy = false;
    }
  }

  Future<void> _hideIn(String id) => _insurgencyAction(() async {
        await _firestore.respawnAsInsurgent(
          gameId: widget.gameId,
          uid: _uid,
          provinceId: id,
        );
        _controller.clearSelection();
        if (mounted) setState(() => _picking = false);
      });

  Future<void> _expand(Province target) => _insurgencyAction(() async {
        if (_battleRunning) return;
        final me = _players.value[_uid];
        final color = me?.color ?? ConqueraColors.accent;
        final fighters = {
          for (final z in me?.insurgentZones ?? const <String>[])
            if (_controller.neighborsOf(z).contains(target.id)) z,
        };
        BattleView view(BattleOutcome outcome) => _battleView(
              target: target,
              fighterIds: fighters,
              defenderSupportIds: const [],
              attackerColor: color,
              defenderColor: ConqueraColors.muted,
              outcome: outcome,
              showOutlines: false,
            );

        _controller.clearSelection();
        _popupAnim.stop();
        _popupAnim.value = 0;
        _fx.value = 0;
        setState(() {
          _popup = null;
          // Stripes stay hidden on the target until the sweep is over.
          _spreadId = target.id;
          _spreadCtl.value = 0;
          _battle = view(BattleOutcome.pending);
        });
        final pan = _panToTarget(target);

        final bool tooFar;
        try {
          tooFar = await _firestore.expandInsurgency(
            gameId: widget.gameId,
            uid: _uid,
            provinceId: target.id,
            neighborsOf: _controller.neighborsOf,
          );
        } catch (_) {
          if (mounted) _endBattle();
          rethrow;
        }
        await pan;
        if (!mounted) return;

        Sfx.play('claim');
        setState(() => _battle = view(BattleOutcome.won));
        _fx.duration = const Duration(milliseconds: 1100);
        await _fx.forward(from: 0);
        if (!mounted) return;
        _showPopup(target, 'infiltrated ', color, subject: me?.displayName);
        await _popupAnim.forward(from: 0);
        if (!mounted) return;
        // The solid sweep gives way to the stripes.
        _spreadCtl.value = 1;
        _endBattle();
        if (tooFar) {
          await _firestore.overthrow(
            gameId: widget.gameId,
            uid: _uid,
            neighborsOf: _controller.neighborsOf,
            force: true,
          );
        }
      });

  /// Overthrows every insurgency that has been hiding too long. Any open
  /// app does it, so it happens even while the insurgent is away.
  void _tickInsurgencies() {
    if (!_provincesLoaded || !_controller.isLoaded) return;
    final now = ServerClock.now();
    for (final p in _players.value.values) {
      final since = p.insurgentSince;
      if (p.insurgentIn == null || since == null) continue;
      if (now.difference(since) < GameRules.autoOverthrowDelay) continue;
      final tried = _autoTried[p.uid];
      if (tried != null && now.difference(tried).inMinutes < 1) continue;
      _autoTried[p.uid] = now;
      _firestore
          .overthrow(
            gameId: widget.gameId,
            uid: p.uid,
            neighborsOf: _controller.neighborsOf,
          )
          .catchError((Object e) => debugPrint('Auto overthrow: $e'));
    }
  }

  Future<void> _overthrow() async {
    final id = _players.value[_uid]?.insurgentIn;
    if (id == null) return;
    await _firestore.overthrow(
      gameId: widget.gameId,
      uid: _uid,
      neighborsOf: _controller.neighborsOf,
    );
    if (mounted) unawaited(_flyToTerritory(id));
  }

  /// The Build button of the insurgent box: the normal buildings menu, but
  /// production buildings only.
  void _openInsurgentBuild(String provinceId) {
    showDialog<void>(
      context: context,
      builder: (_) => ProvinceDetailDialog(
        gameId: widget.gameId,
        uid: _uid,
        provinceId: provinceId,
        provinceName: _controller.provinceById(provinceId)?.name ?? provinceId,
        neighborIds: _controller.neighborsOf(provinceId),
        canSee: true,
        canSeeBuilding: true,
        provinceStates: _provinceStates,
        players: _players,
        firestore: _firestore,
        insurgent: true,
      ),
    );
  }

  /// Respawn button of the death screen.
  Future<void> _respawn() async {
    final id = await _firestore.respawn(
      gameId: widget.gameId,
      uid: _uid,
      spawnCandidates: spawnCandidatesFor(_controller.provinces),
    );
    if (mounted) unawaited(_flyToTerritory(id));
  }

  /// Quit button of the death screen: deletes the player from the world and
  /// goes back to the home screen.
  Future<void> _quit() async {
    await _firestore.quitWorld(gameId: widget.gameId, uid: _uid);
    await SavedWorld.clear();
    if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  /// Where the player's land is: the country they just spawned in, or else
  /// any country they own. Null if neither is known yet.
  Offset? _homePoint() {
    var id = widget.focusProvinceId;
    if (id == null) {
      for (final entry in _provinceStates.value.entries) {
        if (entry.value.ownerId == _uid) {
          id = entry.key;
          break;
        }
      }
    }
    return id == null ? null : _controller.provinceById(id)?.anchor;
  }

  /// provinceId -> owner's color, for the map's owner fills.
  Map<String, Color> _ownerFillColors() {
    final players = _players.value;
    final colors = <String, Color>{};
    _provinceStates.value.forEach((id, state) {
      final owner = players[state.ownerId];
      if (owner != null) colors[id] = owner.color.withAlpha(_ownerFillAlpha);
    });
    colors.addAll(_graceColors);
    colors.addAll(_colorOverrides);
    return colors;
  }

  /// Centre (icon position) and radius, in map units, of each of the
  /// player's radars.
  List<(Offset, double)> _myRadars() {
    final width = _controller.mapSize.width;
    final out = <(Offset, double)>[];
    _provinceStates.value.forEach((id, s) {
      if (s.ownerId != _uid) return;
      final fraction = GameRules.revealRadiusOf(s.buildingType);
      if (fraction <= 0) return;
      final province = _controller.provinceById(id);
      if (province != null) out.add((province.anchor, fraction * width));
    });
    return out;
  }

  List<(Offset, double)> _mySonars() {
    final width = _controller.mapSize.width;
    final out = <(Offset, double)>[];
    _provinceStates.value.forEach((id, s) {
      if (s.ownerId != _uid) return;
      final fraction = GameRules.sonarRadiusOf(s.buildingType);
      if (fraction <= 0) return;
      final province = _controller.provinceById(id);
      if (province != null) out.add((province.anchor, fraction * width));
    });
    return out;
  }

  /// The beams of the player's directional radars.
  List<RadarCone> _myCones() {
    final width = _controller.mapSize.width;
    final out = <RadarCone>[];
    _provinceStates.value.forEach((id, s) {
      if (s.ownerId != _uid) return;
      final fraction = GameRules.sectorRadiusOf(s.buildingType);
      final direction = s.direction;
      if (fraction <= 0 || direction == null) return;
      final province = _controller.provinceById(id);
      // Direction 0 is north, which is -90 degrees on screen.
      if (province != null) {
        out.add((
          province.anchor,
          fraction * width,
          -pi / 2 + direction * pi / 4,
        ));
      }
    });
    return out;
  }

  /// Centre and radius of each of the player's anti espionage buildings.
  List<(Offset, double)> _myGuards() {
    final width = _controller.mapSize.width;
    final out = <(Offset, double)>[];
    _provinceStates.value.forEach((id, s) {
      if (s.ownerId != _uid) return;
      final fraction = GameRules.guardRadiusOf(s.buildingType);
      if (fraction <= 0) return;
      final province = _controller.provinceById(id);
      if (province != null) out.add((province.anchor, fraction * width));
    });
    return out;
  }

  /// Territories inside the player's anti espionage range where somebody is
  /// hiding as an insurgent.
  Set<String> _spottedInsurgencies() {
    final guards = _myGuards();
    if (guards.isEmpty) return const {};
    final width = _controller.mapSize.width;
    final out = <String>{};
    for (final player in _players.value.values) {
      if (player.uid == _uid) continue;
      for (final id in player.insurgentZones) {
      final anchor = _controller.provinceById(id)?.anchor;
      if (anchor != null &&
          guards.any((g) => SpyService.inCircle(anchor, g.$1, g.$2, width))) {
        out.add(id);
      }
      }
    }
    return out;
  }

  bool _isGuarded(String id) => SpyService.isGuarded(
        id,
        _provinceStates.value,
        anchorOf: (p) => _controller.provinceById(p)?.anchor,
        mapWidth: _controller.mapSize.width,
      );

  /// Records the player's spies that have walked into anti espionage.
  void _tickSpies() {
    if (!mounted || !_provincesLoaded || !_controller.isLoaded) return;
    final now = ServerClock.now();
    for (final s in _provinceStates.value.values) {
      final target = s.spyTo;
      final arrive = s.spyArriveAt;
      if (s.ownerId != _uid || target == null || s.spyCaught) continue;
      if (arrive == null || now.isBefore(arrive)) continue;
      if (!_isGuarded(target) || !_catching.add(s.id)) continue;
      _spies
          .markCaught(
              gameId: widget.gameId,
              uid: _uid,
              baseId: s.id,
              targetId: target)
          .then((_) {
        if (mounted) _toast('Your spy was caught.');
      }).catchError((Object e) {
        debugPrint('Spy caught write failed: $e');
      }).whenComplete(() => _catching.remove(s.id));
    }
  }

  /// Like [_canSee], but mines are invisible to radars and watchtowers: only
  /// their owner sees the building.
  bool _canSeeBuilding(String id,
      [List<(Offset, double)>? radars, List<RadarCone>? cones]) {
    final s = _provinceStates.value[id];
    if (s == null) return false;
    if (s.ownerId == _uid) return true;
    if (_inZone(id)) return true; // an insurgent sees their whole zone
    if (GameRules.hiddenFromScouting(s.buildingType)) return false;
    return _canSee(id, radars, cones);
  }

  /// Fog of war: you see your own provinces, every province that borders
  /// one of your watchtowers, and every province whose icon lies inside one
  /// of your radars' range.
  bool _canSee(String id,
      [List<(Offset, double)>? radars, List<RadarCone>? cones]) {
    final states = _provinceStates.value;
    final s = states[id];
    if (s == null) return false;
    if (s.ownerId == _uid) return true;
    if (_inZone(id)) return true; // an insurgent sees their whole zone
    for (final n in _controller.neighborsOf(id)) {
      final ns = states[n];
      if (ns != null &&
          ns.ownerId == _uid &&
          GameRules.revealsNeighbors(ns.buildingType)) {
        return true;
      }
    }
    final province = _controller.provinceById(id);
    if (province == null) return false;
    final width = _controller.mapSize.width;
    for (final (center, radius) in radars ?? _myRadars()) {
      var dx = (province.anchor.dx - center.dx).abs();
      if (width > 0) dx = min(dx, width - dx);
      final dy = province.anchor.dy - center.dy;
      if (dx * dx + dy * dy <= radius * radius) return true;
    }
    for (final cone in cones ?? _myCones()) {
      if (coneContains(cone, province.anchor, width)) return true;
    }
    return false;
  }

  /// Keeps the range overlay in step with the selection: a selected radar
  /// shows every radar's range; a selected missile silo or naval base shows
  /// only its own range ring (red / blue). Fades out otherwise.
  void _syncRadar(Province? selected, ProvinceState? state) {
    final mine = selected != null && state != null && state.ownerId == _uid;
    List<(Offset, double)>? circles;
    Color? edge;
    var sonar = false;
    var cones = const <RadarCone>[];

    final aimId = _missileSiloId;
    final aimProvince = aimId == null ? null : _controller.provinceById(aimId);
    if (aimProvince != null) {
      final fraction = _missileFraction(aimId!);
      circles = [(aimProvince.anchor, fraction * _controller.mapSize.width)];
      edge = ConqueraColors.danger;
    } else if (_navalBaseId != null) {
      // The navy's range stays invisible: reachable countries are outlined.
    } else if (mine && GameRules.sonarRadiusOf(state!.buildingType) > 0) {
      circles = _mySonars();
      sonar = true;
    } else if (mine &&
        (GameRules.revealRadiusOf(state!.buildingType) > 0 ||
            GameRules.sectorRadiusOf(state!.buildingType) > 0)) {
      circles = _myRadars();
      cones = _myCones();
    } else if (mine && GameRules.guardRadiusOf(state!.buildingType) > 0) {
      // A ring only: anti espionage doesn't light up the map.
      circles = _myGuards();
      edge = GameRules.spyColor;
    } else if (mine && GameRules.missileRadiusOf(state!.buildingType) > 0) {
      circles = [
        (
          selected!.anchor,
          _missileFraction(selected!.id) * _controller.mapSize.width
        )
      ];
      edge = ConqueraColors.danger;
    }

    final on = circles != null;

    // A different kind of overlay is already showing: crossfade. The old one
    // shrinks while the new one grows. Done after the frame so no controller
    // is touched during build.
    final changed = edge != _radarEdge ||
        sonar != _radarSonar ||
        (edge != null && !listEquals(circles, _radarCircles));
    if (on && _radarOn && changed) {
      final nextCircles = circles;
      final nextEdge = edge;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_radarOn) return;
        if (nextEdge == _radarEdge &&
            sonar == _radarSonar &&
            listEquals(nextCircles, _radarCircles) &&
            listEquals(cones, _radarCones)) {
          return;
        }
        _outCircles = _radarCircles;
        _outCones = _radarCones;
        _radarCones = cones;
        _outEdge = _radarEdge;
        _outSonar = _radarSonar;
        _radarOutCtl.value = _radarCtl.value;
        _radarOutCtl.reverse();
        _radarCircles = nextCircles;
        _radarEdge = nextEdge;
        _radarSonar = sonar;
        _radarCtl.duration = Duration(milliseconds: sonar ? 2200 : 650);
        _radarCtl.value = 0;
        _radarCtl.forward();
      });
      return;
    }

    if (circles != null) {
      _radarCircles = circles;
      _radarCones = cones;
      _radarEdge = edge;
      _radarSonar = sonar;
      _radarCtl.duration = Duration(milliseconds: sonar ? 2200 : 650);
    }
    if (on == _radarOn) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || on == _radarOn) return;
      _radarOn = on;
      on ? _radarCtl.forward() : _radarCtl.reverse();
    });
  }

  /// What to draw on top of each province: its building's icon and its
  /// power. Provinces with neither get no badge.
  List<MapBadge> _badges() {
    final badges = <MapBadge>[];
    final radars = _myRadars();
    final cones = _myCones();
    _provinceStates.value.forEach((id, state) {
      final province = _controller.provinceById(id);
      if (province == null) return;
      // The insurgent view only shows the hideout and its neighbours.
      if (_zoneHostId != null && !_inZone(id)) return;

      // Briefly show what is left of a province you just failed to take.
      final revealed = _revealedPower[id];
      if (revealed != null && state.ownerId != _uid) {
        badges.add(
          MapBadge(
            anchor: province.anchor,
            power: revealed < 0 ? 0 : revealed,
            skull: revealed < 0, // -1 = mines
            extent: sqrt(province.bounds.width * province.bounds.height),
            color: _players.value[state.ownerId]?.color,
            opacity: _revealOpacity,
          ),
        );
        return;
      }

      // Fog of war: only provinces you own or see with a radar show a
      // building and power.
      if (!_canSee(id, radars, cones)) return;
      final icon = state.hasBuilding && _canSeeBuilding(id, radars, cones)
          ? GameRules.buildingById(state.buildingType)?.icon
          : null;
      final power = (_frozenTroops.isEmpty
              ? state.troops
              : (_frozenTroops[id] ?? 0))
          .floor();
      if (icon == null && power <= 0 && !state.isNavalBase) return;

      badges.add(
        MapBadge(
          anchor: province.anchor,
          icon: icon,
          power: power,
          navy: state.isNavalBase && state.awayFleet(ServerClock.now()) == null
              ? state.navy.floor()
              : null,
          extent: sqrt(province.bounds.width * province.bounds.height),
          color: _players.value[state.ownerId]?.color,
          light: _inZone(id),
        ),
      );
    });
    return badges;
  }

  /// False when none of the player's provinces that would take part holds
  /// more than 1 power: a province with only 1 power can't attack or claim.
  /// A claim uses the bordering provinces (a barracks can pay for it); an
  /// attack also counts the barracks that join it.
  bool _canSplitPower(Province target, {required bool claim}) {
    if (_fleetsAt(target.id).isNotEmpty) return true;
    final states = _provinceStates.value;
    final ids = {
      ..._myBorderingIds(target),
      if (!claim) ..._supportLinks(target).keys,
    };
    return ids.any((id) {
      final s = states[id];
      return s != null && GameRules.canFight(s.troops, s.buildingType);
    });
  }

  /// Ids of the provinces the local player owns that border [target].
  Set<String> _myBorderingIds(Province target) {
    final states = _provinceStates.value;
    return {
      for (final id in _controller.neighborsOf(target.id))
        if (states[id]?.ownerId == _uid) id,
    };
  }

  /// Buys the unclaimed [target] (it must border one of the player's
  /// provinces). Asks first, then plays the annexation on the map.
  /// Territories the local player owns (the claim price grows with it).
  int get _ownedTerritories =>
      _provinceStates.value.values.where((s) => s.ownerId == _uid).length;

  Future<void> _claim(Province target, {String? navalBaseId}) async {
    if (_battleRunning) return;
    // Without a land border the claim is made by the fleet offshore.
    if (navalBaseId == null && _myBorderingIds(target).isEmpty) {
      final fleets = _fleetsAt(target.id);
      if (fleets.isNotEmpty) navalBaseId = fleets.first;
    }
    await _runClaim(target, navalBaseId: navalBaseId);
  }

  /// Buys [target] and plays the same camera flight and sweep as a won
  /// attack, without the war borders, then the "annexed" pop-up.
  Future<void> _runClaim(Province target, {String? navalBaseId}) async {
    if (_battleRunning) return;
    final me = _players.value[_uid];
    final attackerColor = me?.color ?? ConqueraColors.accent;
    final messenger = ScaffoldMessenger.of(context);
    final fighters =
        navalBaseId != null ? {navalBaseId} : _myBorderingIds(target);

    _controller.clearSelection();
    _popupAnim.stop();
    _popupAnim.value = 0;
    _popup = null;
    _fx.value = 0;
    setState(() {
      // Keep the land looking unclaimed until the sweep reaches it.
      _colorOverrides = {target.id: Colors.transparent};
      _frozenTroops = _snapshotTroops();
      _hiddenIds = const {};
      _battle = _battleView(
        target: target,
        fighterIds: fighters,
        defenderSupportIds: const [],
        attackerColor: attackerColor,
        defenderColor: ConqueraColors.muted,
        outcome: BattleOutcome.pending,
        showOutlines: false,
      );
    });

    // Fly to the territory while the claim goes to the server.
    final pan = _panToTarget(target);

    String? error;
    try {
      if (navalBaseId != null) {
        await _firestore.navalClaim(
          gameId: widget.gameId,
          uid: _uid,
          baseId: navalBaseId,
          provinceId: target.id,
          neighborIds: _controller.neighborsOf(target.id),
        );
      } else {
        await _firestore.claimUnclaimedProvince(
          gameId: widget.gameId,
          uid: _uid,
          provinceId: target.id,
          neighborIds: _controller.neighborsOf(target.id),
        );
      }
    } on GameActionException catch (e) {
      error = e.message;
    } catch (e) {
      debugPrint('Claim failed: $e');
      error = 'Something went wrong. Try again.';
    }
    await pan;
    if (!mounted) return;

    if (error != null) {
      _endBattle();
      messenger.showSnackBar(SnackBar(content: Text(error)));
      return;
    }

    Sfx.play('claim');
    setState(() {
      _battle = _battleView(
        target: target,
        fighterIds: fighters,
        defenderSupportIds: const [],
        attackerColor: attackerColor,
        defenderColor: ConqueraColors.muted,
        outcome: BattleOutcome.won,
        showOutlines: false,
      );
    });
    _fx.duration = const Duration(milliseconds: 1100);
    await _fx.forward(from: 0);
    if (!mounted) return;
    setState(() {
      _colorOverrides = {target.id: attackerColor.withAlpha(_ownerFillAlpha)};
      _frozenTroops = const {}; // the troops split now
    });
    _showPopup(
      target,
      'annexed ',
      attackerColor,
      subject: _players.value[_uid]?.displayName,
    );

    await _popupAnim.forward(from: 0);
    if (!mounted) return;
    _endBattle();
  }

  /// Asks first, then gives [target] up and plays the sweep in reverse.
  Future<void> _abandon(Province target) async {
    if (_battleRunning) return;
    final power = (_provinceStates.value[target.id]?.troops ?? 0).floor();
    final heirs = _myBorderingIds(target).length;
    final message = power <= 0
        ? 'It becomes neutral.'
        : heirs == 0
            ? 'It becomes neutral. Its $power power is lost.'
            : 'It becomes neutral. Its $power power is split among '
                '$heirs bordering ${heirs == 1 ? 'territory' : 'territories'}.';
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: ConqueraColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: ConqueraColors.divider),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Padding(
            padding: const EdgeInsets.all(ConqueraSpace.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Abandon ${target.name}?',
                  textAlign: TextAlign.center,
                  style: ConqueraText.title.copyWith(fontSize: 20),
                ),
                const SizedBox(height: ConqueraSpace.sm),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: ConqueraText.label,
                ),
                const SizedBox(height: ConqueraSpace.lg),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: ConqueraSpace.sm),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(context, true),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: ConqueraColors.danger,
                          side: BorderSide(color: ConqueraColors.danger),
                        ),
                        child: const Text('Abandon'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (yes != true || !mounted || _battleRunning) return;

    final me = _players.value[_uid];
    final color = me?.color ?? ConqueraColors.accent;
    final messenger = ScaffoldMessenger.of(context);
    final mine = _myBorderingIds(target);

    _controller.clearSelection();
    _popupAnim.stop();
    _popupAnim.value = 0;
    _popup = null;
    _fx.value = 0;
    setState(() {
      _colorOverrides = {target.id: Colors.transparent};
      _frozenTroops = _snapshotTroops();
      _hiddenIds = const {};
      _battle = _battleView(
        target: target,
        fighterIds: mine,
        defenderSupportIds: const [],
        attackerColor: color,
        defenderColor: ConqueraColors.muted,
        outcome: BattleOutcome.abandoned,
        showOutlines: false,
      );
    });
    final pan = _panToTarget(target);

    String? error;
    try {
      await _firestore.abandonProvince(
        gameId: widget.gameId,
        uid: _uid,
        provinceId: target.id,
        neighborIds: _controller.neighborsOf(target.id),
      );
    } on GameActionException catch (e) {
      error = e.message;
    } catch (e) {
      debugPrint('Abandon failed: $e');
      error = 'Something went wrong. Try again.';
    }
    await pan;
    if (!mounted) return;
    if (error != null) {
      _endBattle();
      messenger.showSnackBar(SnackBar(content: Text(error)));
      return;
    }

    _fx.duration = const Duration(milliseconds: 1100);
    await _fx.forward(from: 0);
    if (!mounted) return;
    setState(() => _frozenTroops = const {});
    _showPopup(target, 'abandoned ', color, subject: me?.displayName);
    await _popupAnim.forward(from: 0);
    if (!mounted) return;
    _endBattle();
  }

  /// Barracks the player owns that could join an attack on [target]:
  /// candidate province id -> the player's bordering provinces it touches.
  /// (The battle re-checks this on the server side of the transaction.)
  Map<String, Set<String>> _supportLinks(Province target) {
    final states = _provinceStates.value;
    final border = _controller.neighborsOf(target.id);
    final links = <String, Set<String>>{};
    for (final b in border) {
      if (states[b]?.ownerId != _uid) continue;
      for (final m in _controller.neighborsOf(b)) {
        if (m == target.id || border.contains(m)) continue;
        final state = states[m];
        if (state == null || state.ownerId != _uid) continue;
        if (!GameRules.supportsAttacks(state.buildingType)) continue;
        (links[m] ??= <String>{}).add(b);
      }
    }
    return links;
  }

  /// The map point at the middle of the screen right now.
  Offset _currentFocus() {
    final m = _transform.value;
    final scale = m.getMaxScaleOnAxis();
    return Offset(
      (_viewport.width / 2 - m.storage[12]) / scale,
      (_viewport.height / 2 - m.storage[13]) / scale,
    );
  }

  void _applyCameraFrame() {
    if (_viewport.isEmpty) return;
    final t = Curves.easeInOutCubic.transform(_cam.value);
    final scale = _camFromScale * pow(_camToScale / _camFromScale, t);
    final focus = Offset.lerp(_camFromFocus, _camToFocus, t)!;
    _transform.value = Matrix4.identity()
      ..translate(
        _viewport.width / 2 - focus.dx * scale,
        _viewport.height / 2 - focus.dy * scale,
      )
      ..scale(scale);
  }

  /// Smoothly moves the camera so [focus] (map coordinates) is centered,
  /// zooming in only if [minScale] asks for more than the current zoom.
  Future<void> _panTo(Offset focus, {double minScale = 0}) async {
    if (_viewport.isEmpty) return;
    final minZoom = _minScaleFor(_viewport);
    final maxZoom = max(_maxScale, minZoom * 14);
    final current = _transform.value.getMaxScaleOnAxis();
    final scale = max(current, minScale).clamp(minZoom, maxZoom).toDouble();
    await _flyCamera(focus, scale);
  }

  /// Animates the camera to [focus] at exactly [scale].
  Future<void> _flyCamera(Offset focus, double scale) async {

    // The world wraps: fly to whichever copy of the target is nearest, so
    // the camera takes the short way round. The camera controller keeps the
    // result inside the vertical limits.
    final map = _controller.mapSize;
    final from = _currentFocus();
    var targetX = focus.dx;
    if (map.width > 0) {
      targetX -= map.width * ((targetX - from.dx) / map.width).round();
    }
    final target = Offset(targetX, focus.dy);

    _camFromFocus = from;
    _camToFocus = target;
    _camFromScale = _transform.value.getMaxScaleOnAxis();
    _camToScale = scale;
    await _cam.forward(from: 0);
  }

  /// Flies the camera to [target] (the country being invaded or claimed),
  /// zooming in a little if it is too small to see the animation.
  Future<void> _panToTarget(Province target) {
    final current = _transform.value.getMaxScaleOnAxis();
    final targetSide = max(target.bounds.longestSide, 1.0);
    final wanted = _minTargetPx / targetSide;
    return _panTo(target.anchor, minScale: wanted > current ? wanted : 0);
  }

  /// Opens the battle preview against [target]. Confirming closes it and
  /// hands back the ids of the fighting provinces; the fight itself then
  /// plays on the map.
  Future<void> _openAttack(Province target) async {
    if (_battleRunning) return;
    final fighters = await showDialog<Set<String>>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AttackDialog(
        uid: _uid,
        targetId: target.id,
        targetName: target.name,
        neighborIds: _controller.neighborsOf(target.id),
        supportLinks: _supportLinks(target),
        targetVisible: _canSee(target.id),
        provinceNames: {
          for (final p in _controller.provinces) p.id: p.name,
        },
        provinceStates: _provinceStates,
        players: _players,
        fleetBaseIds: _fleetsAt(target.id),
      ),
    );
    if (fighters == null || !mounted) return;
    try {
      await _runBattle(target, fighters);
    } catch (e, st) {
      debugPrint('Battle animation failed: $e');
      debugPrintStack(stackTrace: st);
      if (mounted) _endBattle();
    }
  }

  /// Direction the attack comes from: from the middle of the fighting
  /// provinces toward the target.
  Offset _attackDirection(Province target, Iterable<String> fighterIds) {
    final border = _controller.neighborsOf(target.id);
    var ids = [for (final id in fighterIds) if (border.contains(id)) id];
    if (ids.isEmpty) ids = fighterIds.toList();

    var sum = Offset.zero;
    var count = 0;
    for (final id in ids) {
      final p = _controller.provinceById(id);
      if (p == null) continue;
      sum += p.anchor;
      count++;
    }
    if (count == 0) return const Offset(1, 0);
    final from = sum / count.toDouble();
    final delta = target.anchor - from;
    return delta.distance < 0.001 ? const Offset(1, 0) : delta / delta.distance;
  }

  /// The defender's barracks that border [target] and so help defend it.
  Set<String> _defenderSupportIds(Province target) {
    final states = _provinceStates.value;
    final defenderId = states[target.id]?.ownerId;
    if (defenderId == null) return const {};
    return {
      for (final id in _controller.neighborsOf(target.id))
        if (id != target.id &&
            states[id]?.ownerId == defenderId &&
            GameRules.supportsAttacks(states[id]!.buildingType))
          id,
    };
  }

  BattleView _battleView({
    required Province target,
    required Iterable<String> fighterIds,
    required Iterable<String> defenderSupportIds,
    required Color attackerColor,
    required Color defenderColor,
    required BattleOutcome outcome,
    bool showOutlines = true,
  }) {
    return BattleView(
      attackerPaths: [
        for (final id in fighterIds)
          if (_controller.provinceById(id) != null)
            _controller.provinceById(id)!.path,
      ],
      attackerColor: attackerColor,
      targetPath: target.path,
      defenderSupportPaths: [
        for (final id in defenderSupportIds)
          if (_controller.provinceById(id) != null)
            _controller.provinceById(id)!.path,
      ],
      defenderColor: defenderColor,
      outcome: outcome,
      sweepDirection: _attackDirection(target, fighterIds),
      fillAlpha: _ownerFillAlpha,
      showOutlines: showOutlines,
    );
  }

  /// Runs the attack against the server and plays what happens on the map.
  Future<void> _runBattle(
    Province target,
    Set<String> previewFighters,
  ) async {
    final players = _players.value;
    final states = _provinceStates.value;
    final me = players[_uid];
    final defender = players[states[target.id]?.ownerId];
    final attackerColor = me?.color ?? ConqueraColors.accent;
    final defenderColor = defender?.color ?? ConqueraColors.muted;
    final messenger = ScaffoldMessenger.of(context);
    final previewDefenders = _defenderSupportIds(target);

    // Back to the map: outline everyone involved and freeze the target's
    // current color until the animation has played.
    _controller.clearSelection();
    _popupAnim.stop();
    _popupAnim.value = 0;
    _popup = null;
    _fx.value = 0;
    _pulse.repeat(reverse: true);
    setState(() {
      _colorOverrides = {target.id: defenderColor.withAlpha(_ownerFillAlpha)};
      _frozenTroops = _snapshotTroops();
      _hiddenIds = const {};
      _battle = _battleView(
        target: target,
        fighterIds: previewFighters,
        defenderSupportIds: previewDefenders,
        attackerColor: attackerColor,
        defenderColor: defenderColor,
        outcome: BattleOutcome.pending,
      );
    });

    // Fly to the invaded country while the attack goes to the server.
    final pan = _panToTarget(target);

    final started = DateTime.now();
    AttackResult? result;
    String? error;
    try {
      result = await _firestore.attackProvince(
        gameId: widget.gameId,
        uid: _uid,
        targetId: target.id,
        neighborIds: _controller.neighborsOf(target.id),
        supportLinks: _supportLinks(target),
        fleetBaseIds: _fleetsAt(target.id),
      );
    } on GameActionException catch (e) {
      error = e.message;
    } catch (e) {
      debugPrint('Attack failed: $e');
      error = 'Something went wrong. Try again.';
    }
    // The animation starts once the camera has arrived (and the outlines have
    // been on screen for a moment), even if the server was quick.
    final wait =
        const Duration(milliseconds: 900) - DateTime.now().difference(started);
    if (error == null && !wait.isNegative) await Future<void>.delayed(wait);
    await pan;
    if (!mounted) return;
    debugPrint('Battle result: won=${result?.won} error=$error');

    if (result == null) {
      _endBattle();
      messenger.showSnackBar(
        SnackBar(content: Text(error ?? 'Attack failed.')),
      );
      return;
    }

    final fighters = result.fighterIds.isEmpty
        ? previewFighters
        : result.fighterIds.toSet();

    final defenders = result.defenderSupportIds.toSet();

    Sfx.play(result.won ? 'claim' : 'buzz');

    if (result.won) {
      setState(() {
        _battle = _battleView(
          target: target,
          fighterIds: fighters,
          defenderSupportIds: defenders,
          attackerColor: attackerColor,
          defenderColor: defenderColor,
          outcome: BattleOutcome.won,
        );
      });
      _fx.duration = const Duration(milliseconds: 1100);
      await _fx.forward(from: 0);
      if (!mounted) return;
      // The target is ours now; keep it painted that way until the live data
      // has caught up. The troops split now that the sweep is done.
      setState(() {
        _colorOverrides = {target.id: attackerColor.withAlpha(_ownerFillAlpha)};
        _frozenTroops = const {};
      });
      _showPopup(target, 'annexed ', attackerColor, subject: me?.displayName);
    } else {
      setState(() {
        _hiddenIds = {target.id};
        _battle = _battleView(
          target: target,
          fighterIds: fighters,
          defenderSupportIds: defenders,
          attackerColor: attackerColor,
          defenderColor: defenderColor,
          outcome: BattleOutcome.lost,
        );
      });
      _fx.duration = const Duration(milliseconds: 825);
      await _fx.forward(from: 0);
      if (!mounted) return;
      setState(() {
        _hiddenIds = const {};
        _frozenTroops = const {};
      });
      if (result.trapped) {
        setState(() {
          _popup = _Popup(
            anchor: target.anchor,
            lead: 'Blown up by mines',
            name: '',
            nameColor: ConqueraColors.danger,
          );
        });
      } else {
        _showPopup(target, 'Failed to annex ', attackerColor);
      }
      _revealLeftover(
        target.id,
        result.defenderPowerLeft,
        skull: result.trapped,
      );
    }

    // Keep the outlines up while the pop-up is read, then clear everything.
    await _popupAnim.forward(from: 0);
    if (!mounted) return;
    _endBattle();
  }

  /// Shows the defender's remaining power on the map for a few seconds,
  /// then fades it away.
  Future<void> _revealLeftover(
    String id,
    double left, {
    bool skull = false,
  }) async {
    // -1 makes the badge draw a skull instead of a number.
    setState(() => _revealedPower = {id: skull ? -1 : left.floor()});
    await _revealCtl.forward(from: 0);
    if (!mounted) return;
    setState(() => _revealedPower = const {});
  }

  void _showPopup(
    Province target,
    String lead,
    Color nameColor, {
    String? subject,
  }) {
    setState(() {
      _popup = _Popup(
        anchor: target.anchor,
        subject: subject,
        lead: lead,
        name: target.name,
        nameColor: nameColor,
      );
    });
  }

  // --- Watching other players' battles -----------------------------------

  void _onBattleEvent(BattleEvent e) {
    if (!_seenEventIds.add(e.id)) return;
    if (e.attackerId == _uid) return; // the attacker plays their own fight
    final at = e.at;
    if (at != null && ServerClock.now().difference(at).inSeconds > 20) return;
    if (e.defenderId == _uid) _raiseAttackAlert(e);
    _eventQueue.add(e);
    _drainEvents();
  }

  void _raiseAttackAlert(BattleEvent e) {
    final target = _controller.provinceById(e.targetId);
    final attacker = _players.value[e.attackerId]?.displayName ?? 'A player';
    setState(() {
      _underAttack = true;
      _alertTargetId = target?.id;
      _alertDetail = target == null
          ? '$attacker is attacking you'
          : '$attacker is invading ${target.name}';
    });
  }

  /// Plays queued battles one after another, waiting for this player's own
  /// battle (or the previous one) to finish first.
  Future<void> _drainEvents() async {
    if (_drainingEvents) return;
    _drainingEvents = true;
    try {
      while (mounted && _eventQueue.isNotEmpty) {
        if (_battleRunning) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          continue;
        }
        final e = _eventQueue.removeAt(0);
        try {
          await _spectateBattle(e);
        } catch (err, st) {
          debugPrint('Spectating failed: $err');
          debugPrintStack(stackTrace: st);
          if (mounted) _endBattle();
        }
      }
    } finally {
      _drainingEvents = false;
    }
  }

  /// Replays [e] on this map: the sweep and (for a conquest) the "player
  /// annexed country" pop-up. Other players' fights get no pulsing borders.
  Future<void> _spectateBattle(BattleEvent e) async {
    final target = _controller.provinceById(e.targetId);
    if (target == null || !mounted) return;
    final players = _players.value;
    final attacker = players[e.attackerId];
    final defender = e.defenderId == null ? null : players[e.defenderId];
    // An attack on this player: highlight the borders (the camera stays put;
    // the alert can be tapped to fly there).
    final onMe = e.defenderId == _uid;
    final attackerColor = attacker?.color ?? ConqueraColors.accent;
    final defenderColor = defender?.color ?? ConqueraColors.muted;

    _popupAnim.stop();
    _popupAnim.value = 0;
    _popup = null;
    _fx.value = 0;

    if (e.abandoned) {
      final name = attacker?.displayName ?? 'A player';
      setState(() {
        _colorOverrides = {target.id: Colors.transparent};
        _graceColors.remove(target.id);
        _graceTimers.remove(target.id)?.cancel();
        _hiddenIds = const {};
        _battle = _battleView(
          target: target,
          fighterIds: e.fighterIds,
          defenderSupportIds: const [],
          attackerColor: attackerColor,
          defenderColor: ConqueraColors.muted,
          outcome: BattleOutcome.abandoned,
          showOutlines: false,
        );
      });
      if (_cameraFollowsBattles) await _panToTarget(target);
      if (!mounted) return;
      _fx.duration = const Duration(milliseconds: 1100);
      await _fx.forward(from: 0);
      if (!mounted) return;
      _showPopup(target, 'abandoned ', attackerColor, subject: name);
      await _popupAnim.forward(from: 0);
      if (mounted) _endBattle();
      return;
    }

    _pulse.repeat(reverse: true);
    setState(() {
      // The live data already shows the result; keep the old owner's color
      // until the sweep has played.
      _colorOverrides = {target.id: defenderColor.withAlpha(_ownerFillAlpha)};
      _graceColors.remove(target.id);
      _graceTimers.remove(target.id)?.cancel();
      _hiddenIds = const {};
      _battle = _battleView(
        target: target,
        fighterIds: e.fighterIds,
        defenderSupportIds: e.defenderSupportIds,
        attackerColor: attackerColor,
        defenderColor: defenderColor,
        outcome: BattleOutcome.pending,
        showOutlines: onMe,
      );
    });

    if (_cameraFollowsBattles) await _panToTarget(target);
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted) return;

    if (e.won) {
      setState(() {
        _battle = _battleView(
          target: target,
          fighterIds: e.fighterIds,
          defenderSupportIds: e.defenderSupportIds,
          attackerColor: attackerColor,
          defenderColor: defenderColor,
          outcome: BattleOutcome.won,
          showOutlines: onMe,
        );
      });
      _fx.duration = const Duration(milliseconds: 1100);
      await _fx.forward(from: 0);
      if (!mounted) return;
      setState(() {
        _colorOverrides = {target.id: attackerColor.withAlpha(_ownerFillAlpha)};
      });
      _showPopup(
        target,
        'annexed ',
        attackerColor,
        subject: attacker?.displayName ?? 'A player',
      );
    } else {
      setState(() {
        _hiddenIds = {target.id};
        _battle = _battleView(
          target: target,
          fighterIds: e.fighterIds,
          defenderSupportIds: e.defenderSupportIds,
          attackerColor: attackerColor,
          defenderColor: defenderColor,
          outcome: BattleOutcome.lost,
          showOutlines: onMe,
        );
      });
      _fx.duration = const Duration(milliseconds: 825);
      await _fx.forward(from: 0);
      if (!mounted) return;
      setState(() => _hiddenIds = const {});
      _showPopup(
        target,
        'failed to annex ',
        attackerColor,
        subject: attacker?.displayName ?? 'A player',
      );
    }

    await _popupAnim.forward(from: 0);
    if (!mounted) return;
    _endBattle();
  }

  /// Minimal "X is invading Y" pill at the bottom of the screen. Tap it to
  /// fly to the invaded province; the camera never moves on its own.
  Widget _attackAlert() {
    return Positioned(
      left: ConqueraSpace.md,
      right: ConqueraSpace.md,
      bottom: ConqueraSpace.md + MediaQuery.of(context).padding.bottom,
      child: IgnorePointer(
        ignoring: !_underAttack,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          opacity: _underAttack ? 1 : 0,
          child: Center(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _panToAlert,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: ConqueraSpace.md,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: ConqueraColors.surface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: ConqueraColors.divider),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x2212324A),
                      blurRadius: 10,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: ConqueraColors.danger,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        _alertDetail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ConqueraText.name.copyWith(fontSize: 14),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Tapping the alert: fly to the province being invaded.
  void _panToAlert() {
    final id = _alertTargetId;
    final target = id == null ? null : _controller.provinceById(id);
    if (target != null) _panToTarget(target);
  }

  void _endBattle() {
    _pulse.stop();
    _fx.value = 0;
    setState(() {
      _battle = null;
      _underAttack = _eventQueue.any((q) => q.defenderId == _uid);
      if (_underAttack) {
        final next = _eventQueue.firstWhere((q) => q.defenderId == _uid);
        final nextTarget = _controller.provinceById(next.targetId);
        final who = _players.value[next.attackerId]?.displayName ?? 'A player';
        _alertTargetId = nextTarget?.id;
        _alertDetail = nextTarget == null
            ? '$who is attacking you'
            : '$who is invading ${nextTarget.name}';
      }
      _colorOverrides = const {};
      _frozenTroops = const {};
      _hiddenIds = const {};
      _popup = null;
    });
  }

  /// Opens the build / reinforce window for [province].
  // --- Missile silo ------------------------------------------------------

  /// The USE button beside Manage.
  void _useBuilding(Province province, ProvinceState? state) {
    if (_battleRunning || state == null || state.ownerId != _uid) return;
    if (state.buildingType == 'chokepoint') {
      showDialog<void>(
        context: context,
        builder: (_) => ChokeMenu(
          gameId: widget.gameId,
          uid: _uid,
          gateId: province.id,
          provinceNames: {
            for (final p in _controller.provinces) p.id: p.name,
          },
          provinceStates: _provinceStates,
          players: _players,
        ),
      );
      return;
    }
    if (state.buildingType == 'port') {
      showDialog<void>(
        context: context,
        builder: (_) => PortMenu(
          gameId: widget.gameId,
          uid: _uid,
          portId: province.id,
          provinceNames: {
            for (final p in _controller.provinces) p.id: p.name,
          },
          provinceStates: _provinceStates,
          players: _players,
        ),
      );
      return;
    }
    if (state.isNavalBase) {
      _openNavyMenu(province);
      return;
    }
    if (state.buildingType == GameRules.spyNetworker.id) {
      showDialog<void>(
        context: context,
        builder: (_) => SpyMenu(
          gameId: widget.gameId,
          uid: _uid,
          baseId: province.id,
          provinceNames: _provinceNames,
          provinceStates: _provinceStates,
          players: _players,
          isGuarded: _isGuarded,
        ),
      );
      return;
    }
    if (state.buildingType == GameRules.directionalRadar.id) {
      showDialog<void>(
        context: context,
        builder: (_) => RadarMenu(
          gameId: widget.gameId,
          uid: _uid,
          baseId: province.id,
          baseName: province.name,
          provinceStates: _provinceStates,
        ),
      );
      return;
    }
    if (state.buildingType == GameRules.exportTracker.id) {
      showDialog<void>(
        context: context,
        builder: (_) => ExportMenu(
          uid: _uid,
          baseId: province.id,
          baseName: province.name,
          neighborIds: _controller.neighborsOf(province.id),
          provinceStates: _provinceStates,
          players: _players,
        ),
      );
      return;
    }
    if (GameRules.missileRadiusOf(state.buildingType) <= 0) return;

    final readyAt = state.missileReadyAt;
    final now = ServerClock.now();
    if (readyAt != null && now.isBefore(readyAt)) {
      final mins = (readyAt.difference(now).inSeconds / 60).ceil();
      _toast('This silo reloads in $mins min.');
      return;
    }
    final gold = _players.value[_uid]?.goldAt(now) ?? 0;
    final missilePrice = _missileCostOf(province.id);
    if (gold < missilePrice) {
      _toast('A missile costs $missilePrice gold.');
      return;
    }
    setState(() => _missileSiloId = province.id);
  }

  void _cancelMissile() {
    if (_missileSiloId == null && _navalBaseId == null) return;
    setState(() {
      _missileSiloId = null;
      _navalBaseId = null;
    });
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  bool _inMissileRange(String siloId, Province target) =>
      _inRange(siloId, target, _missileFraction(siloId));

  /// Missile arsenals (same owner, max 1 counts) bordering the silo.
  int _arsenalsAround(String siloId) {
    final silo = _provinceStates.value[siloId];
    if (silo == null) return 0;
    return GameRules.arsenalCount([
      for (final n in _controller.neighborsOf(siloId))
        if (_provinceStates.value[n]?.ownerId == silo.ownerId)
          _provinceStates.value[n]!.buildingType,
    ]);
  }

  /// Missile range of the silo in [siloId], widened by a bordering booster.
  double _missileFraction(String siloId) {
    final silo = _provinceStates.value[siloId];
    final boosted = silo != null &&
        _controller.neighborsOf(siloId).any((n) {
          final s = _provinceStates.value[n];
          return s?.ownerId == silo.ownerId &&
              s?.buildingType == GameRules.rangeBooster.id;
        });
    return GameRules.missileRadiusWith(silo?.buildingType ?? '', boosted);
  }

  /// Gold one missile from the silo in [siloId] costs.
  int _missileCostOf(String siloId) =>
      GameRules.missileCostWith(_arsenalsAround(siloId));

  bool _inNavalRange(String baseId, Province target) =>
      _inRange(baseId, target, _navalFraction(baseId));

  /// Naval range of the base in [baseId], widened by its bordering
  /// shipyards (same owner, max 2 count).
  double _navalFraction(String baseId) {
    final base = _provinceStates.value[baseId];
    if (base == null) return 0;
    final yards = GameRules.shipyardCount([
      for (final n in _controller.neighborsOf(baseId))
        if (_provinceStates.value[n]?.ownerId == base.ownerId)
          _provinceStates.value[n]!.buildingType,
    ]);
    return GameRules.navalRadiusWith(base.buildingType, yards);
  }

  bool _inRange(String fromId, Province target, double fraction) {
    final silo = _controller.provinceById(fromId);
    if (silo == null || fraction <= 0) return false;
    final width = _controller.mapSize.width;
    var dx = (target.anchor.dx - silo.anchor.dx).abs();
    if (width > 0) dx = min(dx, width - dx);
    final dy = target.anchor.dy - silo.anchor.dy;
    final r = fraction * width;
    return dx * dx + dy * dy <= r * r;
  }

  /// Outlines of the enemy territories the aiming silo can hit.
  List<Path> _missileTargetPaths() {
    final siloId = _missileSiloId;
    if (siloId == null) return const [];
    final paths = <Path>[];
    _provinceStates.value.forEach((id, state) {
      final ownerId = state.ownerId;
      if (id == siloId || ownerId == null || ownerId == _uid) return;
      final p = _controller.provinceById(id);
      if (p == null || !_inMissileRange(siloId, p)) return;
      paths.add(p.path);
    });
    return paths;
  }

  /// The selected dome's protection: its own territory plus every bordering
  /// territory its owner holds (the same rule missiles are checked with).
  /// Null when the selection isn't one of the player's domes.
  ({Path dome, List<Path> covered})? _shieldArea() {
    final selected = _controller.selectedProvince;
    if (selected == null) return null;
    final state = _provinceStates.value[selected.id];
    if (state == null ||
        state.ownerId != _uid ||
        !GameRules.missileShield(state.buildingType)) {
      return null;
    }
    final covered = <Path>[];
    for (final id in _controller.neighborsOf(selected.id)) {
      if (_provinceStates.value[id]?.ownerId != _uid) continue;
      final p = _controller.provinceById(id);
      if (p != null) covered.add(p.path);
    }
    return (dome: selected.path, covered: covered);
  }

  /// Outlines of the coastal enemy territories the aiming base can attack.
  List<Path> _navalTargetPaths() {
    final baseId = _navalBaseId;
    if (baseId == null) return const [];
    final paths = <Path>[];
    // Enemy and unclaimed coastal territories (unclaimed ones may have no
    // province document yet, so walk the map rather than the states).
    for (final p in _controller.provinces) {
      final ownerId = _provinceStates.value[p.id]?.ownerId;
      if (p.id == baseId || ownerId == _uid) continue;
      if (!_navalReach.contains(p.id)) continue;
      paths.add(p.path);
    }
    return paths;
  }

  /// In range as the crow flies and also by an actual sea route.
  Future<SeaReach> _sea() => _seaReach ??=
      SeaReach.build(_controller.provinces, _controller.mapSize);

  /// The sea route between two territories, or null while it is being worked
  /// out. An empty list means no sea joins them.
  List<Offset>? _routeOf(Province base, Province target,
      {bool canals = false}) {
    final key = '${canals ? 'port:' : ''}${base.id}>${target.id}';
    final known = _routes[key];
    if (known == null && _routing.add(key)) {
      _sea().then((sea) {
        if (!mounted) return;
        setState(() => _routes[key] = sea.route(base, target, canals: canals) ?? const []);
      }).catchError((Object e) {
        debugPrint('Sea route failed: $e');
      });
    }
    return known;
  }

  /// [route] with [length] cut off each end, so ships rest clear of shore.
  List<Offset> _trimmed(List<Offset> route, double length) {
    List<Offset> fromStart(List<Offset> points) {
      var left = length;
      for (var i = 1; i < points.length; i++) {
        final leg = points[i] - points[i - 1];
        if (leg.distance > left) {
          return [
            points[i - 1] + leg * (left / leg.distance),
            ...points.skip(i),
          ];
        }
        left -= leg.distance;
      }
      return [points.last];
    }

    var total = 0.0;
    for (var i = 1; i < route.length; i++) {
      total += (route[i] - route[i - 1]).distance;
    }
    if (total <= length * 3) return route;
    final cut = fromStart(route).reversed.toList();
    return fromStart(cut).reversed.toList();
  }

  Future<Set<String>> _reachOf(Province base) async {
    final sea = await _sea();
    final range = _navalFraction(base.id) * _controller.mapSize.width;
    return {
      for (final id in sea.reachableFrom(base, range))
        if (TerritoryTypes.isCoastal(id) &&
            _inNavalRange(base.id, _controller.provinceById(id)!))
          id,
    };
  }

  final PortService _portService = PortService();
  bool _syncingPorts = false;
  bool _syncAgain = false;

  /// Links whose route has been checked, and where each crosses a chokepoint.
  final Set<String> _spotted = {};
  final Map<String, Map<String, Offset>> _gateSpots = {};

  /// Keeps the income of ports and chokepoints in step with the links. Covers
  /// everything on a link the player is part of, so offline players are
  /// updated too.
  Future<void> _syncPorts(Map<String, ProvinceState> latest) async {
    // Routes need the map: try again once it has loaded.
    if (_controller.provinces.isEmpty) {
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted) _syncPorts(latest);
      });
      return;
    }
    if (_syncingPorts) {
      _syncAgain = true;
      return;
    }
    _syncingPorts = true;
    try {
      do {
        _syncAgain = false;
        final states = _provinceStates.value;
        final links = [
          for (final s in states.values)
            if (s.buildingType == 'port' &&
                s.portTo != null &&
                s.id.compareTo(s.portTo!) < 0 &&
                PortService.connected(s, states))
              s,
        ];
        if (links.any((s) => !_spotted.contains(PortService.keyOf(s)))) {
          final sea = await _sea();
          for (final s in links) {
            final a = _controller.provinceById(s.id);
            final b = _controller.provinceById(s.portTo!);
            if (a == null || b == null) continue;
            final route = _routes['port:${a.id}>${b.id}'] ??=
                sea.route(a, b, canals: true) ?? const [];
            final key = PortService.keyOf(s);
            if (!_spotted.add(key)) continue;
            final spots = sea.chokesOn(route);
            _gateSpots[key] = spots;
            PortService.passes[key] = spots.keys.toSet();
          }
          if (mounted) setState(() {});
        }
        if (!mounted) return;
        final due = <String>{
          for (final s in states.values)
            if (s.ownerId == _uid &&
                (s.buildingType == 'port' || s.buildingType == 'chokepoint'))
              s.id,
        };
        for (final s in links) {
          final gates = PortService.gatesOn(s, states);
          final ids = [s.id, s.portTo!, for (final g in gates) g.id];
          if (ids.any((id) => states[id]?.ownerId == _uid)) due.addAll(ids);
        }
        for (final id in due) {
          final s = states[id]!;
          final income = PortService.incomeOf(s, states);
          if (income == null) continue;
          await _portService.syncIncome(
            gameId: widget.gameId,
            uid: s.ownerId!,
            portId: id,
            income: income,
            type: s.buildingType,
          );
        }
      } while (_syncAgain && mounted);
    } catch (e) {
      debugPrint('Port sync failed: $e');
    } finally {
      _syncingPorts = false;
    }
  }

  Future<void> _openNavyMenu(Province base) async {
    _navalReach = await _reachOf(base);
    if (!mounted) return;
    final send = await showDialog<bool>(
      context: context,
      builder: (_) => NavyMenu(
        gameId: widget.gameId,
        uid: _uid,
        baseId: base.id,
        baseName: base.name,
        neighborIds: _controller.neighborsOf(base.id),
        provinceNames: {
          for (final p in _controller.provinces) p.id: p.name,
        },
        provinceStates: _provinceStates,
        players: _players,
        firestore: _firestore,
        hasTargets: _navalReach
            .any((id) => _provinceStates.value[id]?.ownerId != _uid),
      ),
    );
    if (send != true || !mounted) return;
    setState(() {
      _missileSiloId = null;
      _navalBaseId = base.id;
    });
  }

  /// The player's naval bases whose fleet rests off [targetId] and can fight.
  Set<String> _fleetsAt(String targetId) {
    final now = ServerClock.now();
    return {
      for (final s in _provinceStates.value.values)
        if (s.ownerId == _uid &&
            s.awayFleet(now)?.targetId == targetId &&
            s.awayFleet(now)!.isStationed(now) &&
            GameRules.canAct(s.navy))
          s.id,
    };
  }

  void _tickFleets() {
    if (!mounted) return;
    final now = ServerClock.now();
    var moving = false;
    final phases = <String>[];
    for (final s in _provinceStates.value.values) {
      final fleet = s.awayFleet(now);
      if (fleet == null) continue;
      final stationed = fleet.isStationed(now);
      if (!stationed) moving = true;
      if (stationed && s.ownerId == _uid) {
        _notifs.fleetArrived(
          'f_${s.id}_${fleet.departAt.millisecondsSinceEpoch}',
          uid: _uid,
          targetId: fleet.targetId,
          at: fleet.arriveAt,
        );
      }
      phases.add('${s.id}:$stationed:${fleet.returnAt != null}');
    }
    if (moving && !_fleetAnim.isAnimating) _fleetAnim.repeat();
    if (!moving && _fleetAnim.isAnimating) _fleetAnim.stop();
    final next = phases.join(',');
    if (next != _fleetPhases) setState(() => _fleetPhases = next);
  }

  /// Where a ship rests off [near], on the line to [facing] if possible.
  Offset _waterSpot(Province near, Province facing, double size) =>
      _waterSpots['${near.id}>${facing.id}'] ??= findWaterOnLine(
            province: near,
            toward: facing.anchor,
            all: _controller.provinces,
            mapWidth: _controller.mapSize.width,
            clearance: size * 0.6,
          ) ??
          findWaterSpot(
            target: near,
            from: facing.anchor,
            all: _controller.provinces,
            mapWidth: _controller.mapSize.width,
            clearance: size * 0.6,
          );

  /// Every fleet away from port. Other players' fleets show only when headed
  /// for your land or somewhere you can see. The route is drawn only while
  /// its naval base is selected.
  /// The line to draw while a linked port of the player's (or its partner)
  /// is selected. Empty otherwise.
  List<Offset> _portRoute() {
    final states = _provinceStates.value;
    final port = states[_controller.selectedProvince?.id];
    if (port == null ||
        port.buildingType != 'port' ||
        !PortService.connected(port, states)) {
      return const [];
    }
    final other = states[port.portTo]!;
    if (port.ownerId != _uid && other.ownerId != _uid) return const [];
    // Same direction whichever end is selected.
    final ids = [port.id, other.id]..sort();
    final a = _controller.provinceById(ids.first);
    final b = _controller.provinceById(ids.last);
    if (a == null || b == null) return const [];
    final found = _routeOf(a, b, canals: true);
    if (found == null) return const []; // still being worked out
    final width = _controller.mapSize.width;
    Offset near(Offset p, Offset to) => width > 0
        ? p - Offset(width * ((p.dx - to.dx) / width).round(), 0)
        : p;
    final start = found.isEmpty ? a.anchor : near(a.anchor, found.first);
    final line = [
      start,
      ...found,
      near(b.anchor, found.isEmpty ? start : found.last),
    ];
    // Flow away from the selected port.
    return a.id == port.id ? line : line.reversed.toList();
  }

  PortRoutePainter _portPainter(double size, double wrapWidth) {
    final points = _portRoute();
    // Only tick while there is a line to move.
    if (points.isEmpty) {
      _portFlow.stop();
    } else if (!_portFlow.isAnimating) {
      _portFlow.repeat();
    }
    return PortRoutePainter(
      points: points,
      crosses: points.isEmpty ? const [] : _portCrosses(),
      flow: _portFlow,
      size: size,
      wrapWidth: wrapWidth,
    );
  }

  /// Where the selected port's route is cut by a closed chokepoint.
  List<Offset> _portCrosses() {
    final states = _provinceStates.value;
    final port = states[_controller.selectedProvince?.id];
    if (port == null || port.portTo == null) return const [];
    final spots = _gateSpots[PortService.keyOf(port)];
    return [
      for (final g in PortService.gatesOn(port, states))
        if (g.gateClosed && spots?[Chokepoint.at(g.id)?.name] != null)
          spots![Chokepoint.at(g.id)!.name]!,
    ];
  }

  /// The ships as last drawn, and their icon size, for tapping them.
  List<FleetVoyage> _voyages = const [];
  double _shipSize = 0;

  /// The naval base of your fleet under [point], if any.
  Province? _fleetBaseAt(Offset point, double scale) {
    final now = ServerClock.now();
    final width = _controller.mapSize.width;
    final reach = max(_shipSize * 0.7, 20 / scale);
    for (final v in _voyages) {
      if (!v.mine) continue;
      final delta = v.at(v.fleet.progress(now)).$1 - point;
      var dx = delta.dx;
      if (width > 0) dx -= width * (dx / width).round();
      if (dx * dx + delta.dy * delta.dy > reach * reach) continue;
      for (final s in _provinceStates.value.values) {
        final fleet = s.awayFleet(now);
        if (s.ownerId == _uid && fleet?.departAt == v.fleet.departAt) {
          return _controller.provinceById(s.id);
        }
      }
    }
    return null;
  }

  FleetPainter _fleetPainter(
      double size, double wrapWidth, double powerMinScale) {
    final voyages = _fleetVoyages(size);
    _voyages = voyages;
    _shipSize = size;
    // Only tick while there is a route to move.
    if (!voyages.any((v) => v.showRoute)) {
      _routeFlow.stop();
    } else if (!_routeFlow.isAnimating) {
      _routeFlow.repeat();
    }
    return FleetPainter(
      voyages: voyages,
      transform: _transform,
      powerMinScale: powerMinScale,
      numberSize: _powerPxAtPowerZoom / powerMinScale,
      flow: _routeFlow,
      repaint: _fleetAnim,
      size: size,
      wrapWidth: wrapWidth,
    );
  }

  List<FleetVoyage> _fleetVoyages(double size) {
    final now = ServerClock.now();
    final width = _controller.mapSize.width;
    final selectedId = _controller.selectedProvince?.id;
    final voyages = <FleetVoyage>[];
    final radars = _myRadars();
    final cones = _myCones();
    final sonars = _beamsFor(_mySonars());
    final perTarget = <String, int>{};
    for (final s in _provinceStates.value.values) {
      final fleet = s.awayFleet(now);
      if (fleet == null) continue;
      final target = _controller.provinceById(fleet.targetId);
      final base = _controller.provinceById(s.id);
      if (target == null || base == null) continue;
      // Enemy fleets: visible once they arrive if you can see the target
      // (your own territory always counts). Otherwise only inside your radar.
      final mine = s.ownerId == _uid;
      final stationed = fleet.isStationed(now);
      final seen =
          mine || (stationed && _canSee(target.id, radars, cones));
      if (!seen && radars.isEmpty && cones.isEmpty && sonars.isEmpty) {
        continue;
      }
      final found = _routeOf(base, target);
      if (found == null) continue; // still being worked out
      // No sea route (a fleet sent before this rule): sail straight.
      var route = found.length > 1
          ? _trimmed(found, size * 0.6)
          : [
              _waterSpot(base, target, size),
              _waterSpot(target, base, size),
            ];
      // The world wraps: keep everything on the base's copy of it.
      Offset near(Offset p, Offset to) => width > 0
          ? p - Offset(width * ((p.dx - to.dx) / width).round(), 0)
          : p;
      final shift = near(route.first, base.anchor) - route.first;
      route = [for (final p in route) p + shift];
      if (found.length <= 1) route.last = near(route.last, route.first);
      final n = perTarget[target.id] ?? 0;
      perTarget[target.id] = n + 1;
      route.last += Offset(n * size * 1.1, 0);
      voyages.add(FleetVoyage(
        fleet: fleet,
        route: route,
        from: base.anchor,
        to: near(target.anchor, route.last),
        color: _players.value[s.ownerId]?.color ?? ConqueraColors.muted,
        // An enemy's route would give away where it is heading.
        showRoute: mine && s.id == selectedId && !stationed,
        navy: s.navy.floor(),
        radars: seen ? null : radars,
        cones: cones,
        sonars: sonars,
        mine: mine,
      ));
    }
    return voyages;
  }

  /// Territories one of your fleets has reached.
  List<Path> _stationPaths() {
    final now = ServerClock.now();
    final ids = {
      for (final s in _provinceStates.value.values)
        if (s.ownerId == _uid && s.awayFleet(now)?.isStationed(now) == true)
          s.awayFleet(now)!.targetId,
    };
    return [
      for (final id in ids)
        if (_controller.provinceById(id) != null)
          _controller.provinceById(id)!.path,
    ];
  }

  /// A tap while aiming a navy: the fleet sails to the tapped territory.
  Future<void> _onNavalTap() async {
    final baseId = _navalBaseId;
    final target = _controller.selectedProvince;
    if (baseId == null || target == null || _battleRunning) return;
    if (target.id == baseId) {
      _cancelMissile();
      return;
    }
    // Only the outlined territories react.
    if (_provinceStates.value[target.id]?.ownerId == _uid ||
        !_navalReach.contains(target.id)) {
      return;
    }
    final base = _controller.provinceById(baseId);
    if (base == null) return;
    final width = _controller.mapSize.width;
    var dx = (target.anchor.dx - base.anchor.dx).abs();
    if (width > 0) dx = min(dx, width - dx);
    final distance = width > 0
        ? Offset(dx, target.anchor.dy - base.anchor.dy).distance / width
        : 0.0;
    final travel = GameRules.fleetTravelTime(distance);

    final owner = _players.value[_provinceStates.value[target.id]?.ownerId];
    final sent = await showDialog<bool>(
      context: context,
      builder: (_) => SendFleetDialog(
        targetName: target.name,
        ownerName: owner?.displayName,
        ownerColor: owner?.color,
        travel: travel,
        send: () => _firestore.sendFleet(
          gameId: widget.gameId,
          uid: _uid,
          baseId: baseId,
          targetId: target.id,
          travel: travel,
        ),
      ),
    );
    if (!mounted) return;
    // Cancelled: stay in aiming mode so another target can be picked.
    if (sent == true) _cancelMissile();
    _controller.clearSelection();
    if (sent != true) return;

    final popup = _Popup(
      anchor: target.anchor,
      lead: 'Sending fleet to ',
      name: target.name,
      nameColor: _players.value[_uid]?.color ?? ConqueraColors.accent,
    );
    setState(() => _popup = popup);
    await _popupAnim.forward(from: 0);
    if (mounted && identical(_popup, popup)) setState(() => _popup = null);
  }

  /// A tap while aiming: the tapped territory is the target.
  Future<void> _onMissileTap() async {
    final siloId = _missileSiloId;
    final target = _controller.selectedProvince;
    if (siloId == null || target == null) return;
    if (target.id == siloId) {
      _cancelMissile();
      return;
    }
    final ownerId = _provinceStates.value[target.id]?.ownerId;
    if (ownerId == null || ownerId == _uid) {
      _toast('Pick an enemy territory.');
      return;
    }
    if (!_inMissileRange(siloId, target)) {
      _toast('Out of range.');
      return;
    }


    String? error;
    try {
      await _firestore.fireMissile(
        gameId: widget.gameId,
        uid: _uid,
        siloId: siloId,
        targetId: target.id,
        siloNeighborIds: _controller.neighborsOf(siloId),
      );
    } on GameActionException catch (e) {
      error = e.message;
    } catch (e) {
      debugPrint('Missile failed: $e');
      error = 'Something went wrong. Try again.';
    }
    if (!mounted) return;
    setState(() => _missileSiloId = null);
    _controller.clearSelection();
    if (error != null) _toast(error);
  }

  /// Plays every launch on every player's map.
  void _onMissileEvent(MissileEvent e) {
    if (!_seenMissileIds.add(e.id)) return;
    final at = e.at;
    if (at != null && ServerClock.now().difference(at).inSeconds > 20) return;
    final to = _controller.provinceById(e.targetId);
    if (to == null) return;
    if (e.intercepted) {
      _playIntercept(to);
      return;
    }
    _playBomb(e, to);
  }

  /// A dome swallowed the missile: nothing shakes, a pop-up on the target
  /// says so.
  Future<void> _playIntercept(Province to) async {
    if (_battleRunning) return;
    final popup = _Popup(
      anchor: to.anchor,
      lead: 'Intercepted by dome',
      name: '',
      nameColor: ConqueraColors.danger,
    );
    setState(() => _popup = popup);
    await _popupAnim.forward(from: 0);
    if (mounted && identical(_popup, popup)) setState(() => _popup = null);
  }

  /// The hit territory shakes and flashes red right away; a pop-up names
  /// the building it destroyed.
  Future<void> _playBomb(MissileEvent e, Province to) async {
    setState(() => _bomb = to.path);
    _bombCtl.forward(from: 0).whenComplete(() {
      if (mounted) setState(() => _bomb = null);
    });

    if (_battleRunning) return;
    final name = GameRules.buildingById(e.building)?.name;
    final popup = name != null
        ? _Popup(
            anchor: to.anchor,
            lead: 'Destroyed ',
            name: name,
            nameColor: ConqueraColors.danger,
          )
        : _Popup(
            anchor: to.anchor,
            lead: 'No building destroyed',
            name: '',
            nameColor: ConqueraColors.danger,
          );
    setState(() => _popup = popup);
    await _popupAnim.forward(from: 0);
    if (mounted && identical(_popup, popup)) setState(() => _popup = null);
  }

  /// Opens the income breakdown (the gold readout in the top bar).
  void _openIncome() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _players.value[_uid]?.insurgentIn != null
            ? InsurgentIncomeScreen(
                uid: _uid,
                players: _players,
                provinces: _provinceStates,
                provinceNames: _provinceNames,
                neighborsOf: _controller.neighborsOf,
              )
            : IncomeScreen(
                uid: _uid,
                players: _players,
                provinces: _provinceStates,
                provinceNames: _provinceNames,
                neighborsOf: _controller.neighborsOf,
              ),
      ),
    );
  }

  /// Opens the player's profile (the player in the middle of the top bar).
  void _openProfile() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ProfileScreen(
          uid: _uid,
          players: _players,
          provinces: _provinceStates,
          provinceNames: _provinceNames,
          totalTerritories: _controller.provinces.length,
        ),
      ),
    );
  }

  /// Opens the sidebar straight onto the Log preview.
  void _openLogPreview() {
    setState(() {
      _sidebarLog = true;
      _sidebarOpen = true;
    });
    _markLogSeen();
    _recountLog();
  }

  /// Bottom-left shortcut to the News, with a red count of unseen entries
  /// (including everything that happened while the game was closed).
  Widget _logButton() {
    return Positioned(
      left: ConqueraSpace.md,
      bottom: ConqueraSpace.md + MediaQuery.of(context).padding.bottom,
      child: ValueListenableBuilder<int>(
        valueListenable: _unreadLog,
        builder: (context, unread, _) => Stack(
          clipBehavior: Clip.none,
          children: [
            Material(
              color: ConqueraColors.surface,
              elevation: 2,
              shadowColor: const Color(0x55000000),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: ConqueraColors.divider),
              ),
              child: InkWell(
                customBorder: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                onTap: _openLogPreview,
                child: SizedBox(
                  width: 54,
                  height: 54,
                  child: Icon(
                    Icons.newspaper,
                    size: 26,
                    color: ConqueraColors.ink,
                  ),
                ),
              ),
            ),
            if (unread > 0)
              Positioned(
                top: -6,
                right: -6,
                child: IgnorePointer(
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 21),
                    height: 21,
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: ConqueraColors.danger,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: ConqueraColors.surface,
                        width: 1.5,
                      ),
                    ),
                    child: Text(
                      unread >= 30 ? '30+' : '$unread',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        height: 1.1,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _openNotifications() {
    showDialog<void>(
      context: context,
      builder: (_) => NotificationsDialog(
        controller: _notifs,
        provinces: _controller.provinces,
        players: _players,
      ),
    );
  }

  void _openDetails(Province province) {
    showDialog<void>(
      context: context,
      builder: (_) => ProvinceDetailDialog(
        gameId: widget.gameId,
        uid: _uid,
        provinceId: province.id,
        provinceName: province.name,
        neighborIds: _controller.neighborsOf(province.id),
        canSee: _canSee(province.id),
        canSeeBuilding: _canSeeBuilding(province.id),
        provinceStates: _provinceStates,
        players: _players,
        firestore: _firestore,
      ),
    );
  }

  void _onPointerDown(PointerDownEvent e) => _pointerDown = e.position;

  void _onPointerUp(PointerUpEvent e) {
    final start = _pointerDown;
    _pointerDown = null;
    if (start == null) return;
    if ((e.position - start).distance <= _tapSlop) {
      // The scene holds two copies of the world: fold the tap back onto
      // the first one.
      final p = e.localPosition;
      final w = _controller.mapSize.width;
      var point = w > 0 ? Offset(p.dx % w, p.dy) : p;
      final scale = _transform.value.getMaxScaleOnAxis();
      // Tapping your fleet selects the base it sailed from.
      if (_navalBaseId == null && _missileSiloId == null) {
        point = _fleetBaseAt(point, scale)?.anchor ?? point;
      }
      _controller.selectAt(point, scale: scale);
      // Choosing or playing as a rebel: a tap only selects, and the rebel
      // card shows what can be done there. A rebel can't pick the blacked
      // out land.
      if (_picking || _zoneHostId != null) {
        final id = _controller.selectedProvince?.id;
        if (!_picking && id != null && !_inZone(id)) {
          _controller.clearSelection();
        }
        return;
      }
      if (_panelHidden) setState(() => _panelHidden = false);
      if (_missileSiloId != null) _onMissileTap();
      if (_navalBaseId != null) _onNavalTap();
    }
  }

  /// The text above the attacked territory: a square-cornered tag that fades
  /// in and out quickly on the spot (no movement). Follows the territory as
  /// the map is panned/zoomed.
  Widget _popupWidget(_Popup popup) {
    final t = _popupAnim.value;
    // Draw it on the copy of the world that is closest to the camera.
    final mapWidth = _controller.mapSize.width;
    var anchorX = popup.anchor.dx;
    if (mapWidth > 0) {
      anchorX -= mapWidth * ((anchorX - _currentFocus().dx) / mapWidth).round();
    }
    final point = MatrixUtils.transformPoint(
      _transform.value,
      Offset(anchorX, popup.anchor.dy),
    );
    // Fixed spot above the territory; only the opacity animates.
    const lift = 14.0;
    const fade = 0.22; // ~570 ms in and out of the 2.6 s total
    final edge = t < fade
        ? t / fade
        : (t > 1 - fade ? (1 - t) / fade : 1.0);
    final opacity = Curves.easeInOut.transform(edge.clamp(0.0, 1.0));

    return Stack(
      children: [
        Positioned(
          left: point.dx,
          top: point.dy - lift,
          child: FractionalTranslation(
            translation: const Offset(-0.5, -1),
            child: Opacity(
              opacity: opacity.clamp(0.0, 1.0).toDouble(),
              child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: ConqueraSpace.md,
                    vertical: ConqueraSpace.sm,
                  ),
                  decoration: BoxDecoration(
                    color: ConqueraColors.surface,
                    borderRadius: BorderRadius.zero,
                    border: Border.all(color: ConqueraColors.divider),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x33000000),
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Text.rich(
                    TextSpan(
                      style: ConqueraText.name,
                      children: [
                        if (popup.subject != null)
                          TextSpan(text: '${popup.subject} '),
                        TextSpan(text: popup.lead),
                        TextSpan(
                          text: popup.name,
                          style: TextStyle(color: popup.nameColor),
                        ),
                      ],
                    ),
                  ),
                ),
            ),
          ),
        ),
      ],
    );
  }

  Map<String, String> _namesCache = const {};

  /// province id -> country name, rebuilt only when the map has (re)loaded.
  Map<String, String> get _provinceNames {
    final all = _controller.provinces;
    if (_namesCache.length != all.length) {
      _namesCache = {for (final p in all) p.id: p.name};
    }
    return _namesCache;
  }

  /// Opens the full History screen (attacks you did or faced, buildings
  /// built and destroyed).
  void _openUpdates() {
    setState(() => _sidebarOpen = false);
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 320),
        reverseTransitionDuration: const Duration(milliseconds: 260),
        // Swipes in from the left edge, to the right, like the menu it
        // came from.
        transitionsBuilder: (context, animation, secondary, child) =>
            SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(-1, 0),
            end: Offset.zero,
          ).animate(
            CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeInCubic,
            ),
          ),
          child: child,
        ),
        pageBuilder: (_, __, ___) => UpdatesScreen(
          gameId: widget.gameId,
          uid: _uid,
          firestore: _firestore,
          provinceNames: {
            for (final p in _controller.provinces) p.id: p.name,
          },
          players: _players,
        ),
      ),
    );
  }

  /// Opens the world Log (joins, annexations, battles, eliminations).
  void _openLog() {
    setState(() => _sidebarOpen = false);
    _logOpen = true;
    _markLogSeen();
    _recountLog();
    Navigator.of(context)
        .push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 320),
        reverseTransitionDuration: const Duration(milliseconds: 260),
        // Swipes in from the left edge, to the right, like the menu it
        // came from.
        transitionsBuilder: (context, animation, secondary, child) =>
            SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(-1, 0),
            end: Offset.zero,
          ).animate(
            CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeInCubic,
            ),
          ),
          child: child,
        ),
        pageBuilder: (_, __, ___) => LogScreen(
          gameId: widget.gameId,
          firestore: _firestore,
          provinceNames: {
            for (final p in _controller.provinces) p.id: p.name,
          },
          players: _players,
        ),
      ),
    )
        .then((_) {
      _logOpen = false;
      _markLogSeen();
      _recountLog();
    });
  }

  /// Opens the How to play screen.
  void _openHowToPlay() {
    setState(() => _sidebarOpen = false);
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const HowToPlayScreen()),
    );
  }

  /// Whether the left menu is open (the world blurs behind it).
  bool _sidebarOpen = false;

  @override
  Widget build(BuildContext context) {
    return Stack(
        fit: StackFit.expand,
        children: [
          Scaffold(
            appBar: PlayerTopBar(
              gameId: widget.gameId,
              uid: _uid,
              onProfilePressed: _openProfile,
              onGoldPressed: _openIncome,
              onMenuPressed: () => setState(() {
                _sidebarLog = false;
                _sidebarOpen = true;
              }),
            ),
            body: ListenableBuilder(
              listenable: Listenable.merge([_controller, _provinceStates, _players]),
              builder: (context, _) {
                if (_controller.loadError != null) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(ConqueraSpace.lg),
                      child: Text(
                        'The map could not be loaded.\n${_controller.loadError}',
                        textAlign: TextAlign.center,
                        style: ConqueraText.value,
                      ),
                    ),
                  );
                }
                if (!_controller.isLoaded) {
                  return const Center(child: CircularProgressIndicator());
                }

                // While aiming a missile or navy the panel keeps showing the
                // silo / base.
                final aimId = _missileSiloId ?? _navalBaseId;
                final selected = (aimId == null
                        ? null
                        : _controller.provinceById(aimId)) ??
                    _controller.selectedProvince;
                final selectedState =
                    selected == null ? null : _provinceStates.value[selected.id];
                final selectedOwner = _players.value[selectedState?.ownerId];
                _syncRadar(selected, selectedState);
                if (selected?.id != _panelSeenId) {
                  _panelSeenId = selected?.id;
                  _panelHidden = false;
                }

                // Another player's province gets an Attack button; it only works
                // if one of the player's own provinces borders it.
                final selectedOwnerId = selectedState?.ownerId;
                final isEnemy = selected != null &&
                    selectedOwnerId != null &&
                    selectedOwnerId != _uid;
                final isUnclaimed = selected != null && selectedOwnerId == null;

                // Attacking and claiming need a land border or a fleet offshore.
                final canAttack = selected != null &&
                    (isEnemy || isUnclaimed) &&
                    (_myBorderingIds(selected).isNotEmpty ||
                        _fleetsAt(selected.id).isNotEmpty);
                final canSplit = selected == null ||
                    !canAttack ||
                    _canSplitPower(selected, claim: isUnclaimed);
                final attackReadyAt = _players.value[_uid]?.attackReadyAt;

                return Stack(
                  children: [
                    Positioned.fill(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final viewport = constraints.biggest;
                          _viewport = viewport;
                          _configureCamera(viewport);
                          if (_fittedFor != viewport) {
                            WidgetsBinding.instance.addPostFrameCallback((_) {
                              if (mounted) _fitToViewport(viewport);
                            });
                          }

                          // The zoom-out limit (see _zoomOutTighten).
                          final minScale = _minScaleFor(viewport);
                          // Icons and zoom-in limit don't change as the
                          // empire (and so the zoom-out limit) grows.
                          final baseScale = _zoneHostId != null
                              ? minScale
                              : _baseScaleFor(viewport);
                          final maxScale = max(_maxScale, baseScale * 14);
                          // While hiding, power and buildings show right at the zone's zoom.
                          final powerMinScale = baseScale *
                              (_zoneHostId != null ? 0.9 : _powerZoomFactor);

                          // Two copies of the world side by side, so the
                          // view can scroll past the right edge onto the
                          // left edge of the map again.
                          final mapSize = _controller.mapSize;
                          final sceneSize =
                              Size(mapSize.width * 2, mapSize.height);

                          return ColoredBox(
                            color: _zoneProvinces.isEmpty
                                ? Colors.transparent
                                : Colors.black,
                            child: MapViewport(
                            controller: _transform,
                            contentSize: sceneSize,
                            minScale: minScale,
                            maxScale: maxScale,
                            onInteractionStart: () => _cam.stop(canceled: false),
                            child: Listener(
                              behavior: HitTestBehavior.opaque,
                              onPointerDown: _onPointerDown,
                              onPointerUp: _onPointerUp,
                              child: SizedBox(
                                width: sceneSize.width,
                                height: sceneSize.height,
                                child: Stack(
                                  children: [
                                    CachedMapLayer(
                                      size: sceneSize,
                                      viewport: viewport,
                                      transform: _transform,
                                      painter: MapPainter(
                                        provinces: _controller.provinces,
                                        ownerFillColors: _ownerFillColors(),
                                        hiddenIds: _hiddenIds,
                                        wrapWidth: mapSize.width,
                                      ),
                                    ),
                                    // Zebra stripes: the hideout is also yours.
                                    if (_zoneProvinces.isNotEmpty)
                                      IgnorePointer(
                                        child: RepaintBoundary(
                                          child: CustomPaint(
                                            size: sceneSize,
                                            painter: InsurgencyStripePainter(
                                              hosts: [
                                                for (final p in _zoneProvinces)
                                                  if (_players.value[_uid]
                                                          ?.insurgentZones
                                                          .contains(p.id) ??
                                                      false)
                                                    p,
                                              ],
                                              spreadId: _spreadId,
                                              spread: _spreadCtl,
                                              color: _players.value[_uid]?.color ??
                                                  ConqueraColors.danger,
                                              wrapWidth: mapSize.width,
                                              progress: _maskCtl,
                                            ),
                                          ),
                                        ),
                                      ),
                                    if (_battle != null)
                                      IgnorePointer(
                                        child: RepaintBoundary(
                                          child: CustomPaint(
                                            size: sceneSize,
                                            painter: BattlePainter(
                                              view: _battle!,
                                              pulse: _pulse,
                                              fx: _fx,
                                              transform: _transform,
                                              wrapWidth: mapSize.width,
                                            ),
                                          ),
                                        ),
                                      ),
                                    IgnorePointer(
                                      child: RepaintBoundary(
                                        child: AnimatedBuilder(
                                          animation: Listenable.merge(
                                              [_radarCtl, _radarOutCtl]),
                                          builder: (context, _) => CustomPaint(
                                            size: sceneSize,
                                            // The overlay shrinking out.
                                            painter: RadarPainter(
                                              circles: _outCircles,
                                              cones: _outCones,
                                              edgeColor: _outEdge,
                                              beams: _outSonar
                                                  ? _beamsFor(_outCircles)
                                                  : null,
                                              progress: (_outSonar
                                                      ? Curves.easeInOutSine
                                                      : Curves.easeOutCubic)
                                                  .transform(
                                                      _radarOutCtl.value),
                                              wrapWidth: mapSize.width,
                                            ),
                                            // The overlay growing in.
                                            foregroundPainter: RadarPainter(
                                              circles: _radarCircles,
                                              cones: _radarCones,
                                              edgeColor: _radarEdge,
                                              beams: _radarSonar
                                                  ? _beamsFor(_radarCircles)
                                                  : null,
                                              progress: (_radarSonar
                                                      ? Curves.easeInOutSine
                                                      : Curves.easeOutCubic)
                                                  .transform(_radarCtl.value),
                                              wrapWidth: mapSize.width,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (_zoneProvinces.isNotEmpty)
                                      IgnorePointer(
                                        child: RepaintBoundary(
                                          child: CustomPaint(
                                            size: sceneSize,
                                            painter: InsurgencyMaskPainter(
                                              visible: _zoneProvinces,
                                              hostIds: {
                                                ...?_players.value[_uid]
                                                    ?.insurgentZones,
                                              },
                                              wrapWidth: mapSize.width,
                                              progress: _maskCtl,
                                            ),
                                          ),
                                        ),
                                      ),
                                    IgnorePointer(
                                      child: RepaintBoundary(
                                        child: AnimatedBuilder(
                                          animation: _transform,
                                          builder: (context, _) => CustomPaint(
                                            size: sceneSize,
                                            painter: StationPainter(
                                              paths: _stationPaths(),
                                              scale: _transform.value
                                                  .getMaxScaleOnAxis(),
                                              wrapWidth: mapSize.width,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    IgnorePointer(
                                      child: RepaintBoundary(
                                        child: CustomPaint(
                                          size: sceneSize,
                                          painter: _portPainter(
                                            _iconPxAtMinZoom / baseScale,
                                            mapSize.width,
                                          ),
                                        ),
                                      ),
                                    ),
                                    IgnorePointer(
                                      child: RepaintBoundary(
                                        child: CustomPaint(
                                          size: sceneSize,
                                          painter: _fleetPainter(
                                              _iconPxAtMinZoom / baseScale,
                                              mapSize.width,
                                              powerMinScale),
                                        ),
                                      ),
                                    ),
                                    IgnorePointer(
                                      child: RepaintBoundary(
                                        child: CustomPaint(
                                          size: sceneSize,
                                          painter: BadgePainter(
                                            badges: _badges(),
                                            transform: _transform,
                                            viewport: viewport,
                                            powerMinScale: powerMinScale,
                                            iconSize: _iconPxAtMinZoom / baseScale,
                                            powerSize:
                                                _powerPxAtPowerZoom / powerMinScale,
                                            wrapWidth: mapSize.width,
                                          ),
                                        ),
                                      ),
                                    ),
                                    IgnorePointer(
                                      child: RepaintBoundary(
                                        child: CustomPaint(
                                          size: sceneSize,
                                          painter: InsurgentMarkPainter(
                                            anchors: [
                                              for (final id
                                                  in _spottedInsurgencies())
                                                _controller
                                                    .provinceById(id)!
                                                    .anchor,
                                            ],
                                            size: _iconPxAtMinZoom / baseScale,
                                            wrapWidth: mapSize.width,
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (_missileSiloId != null ||
                                        _navalBaseId != null)
                                      IgnorePointer(
                                        child: RepaintBoundary(
                                          child: AnimatedBuilder(
                                            animation: _transform,
                                            builder: (context, _) => CustomPaint(
                                              size: sceneSize,
                                              painter: TargetPainter(
                                                paths: _navalBaseId != null
                                                    ? _navalTargetPaths()
                                                    : _missileTargetPaths(),
                                                scale: _transform.value
                                                    .getMaxScaleOnAxis(),
                                                color: _navalBaseId != null
                                                    ? GameRules.navyColor
                                                    : ConqueraColors.danger,
                                                wrapWidth: mapSize.width,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    Builder(
                                      builder: (context) {
                                        final shield = _shieldArea();
                                        if (shield == null) {
                                          return const SizedBox.shrink();
                                        }
                                        return IgnorePointer(
                                          child: RepaintBoundary(
                                            child: AnimatedBuilder(
                                              animation: _transform,
                                              builder: (context, _) =>
                                                  CustomPaint(
                                                size: sceneSize,
                                                painter: ShieldPainter(
                                                  domePath: shield.dome,
                                                  paths: shield.covered,
                                                  scale: _transform.value
                                                      .getMaxScaleOnAxis(),
                                                  wrapWidth: mapSize.width,
                                                ),
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                    if (_bomb != null)
                                      IgnorePointer(
                                        child: RepaintBoundary(
                                          child: AnimatedBuilder(
                                            animation: _bombCtl,
                                            builder: (context, _) => CustomPaint(
                                              size: sceneSize,
                                              painter: BombPainter(
                                                path: _bomb!,
                                                progress: _bombCtl.value,
                                                wrapWidth: mapSize.width,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    IgnorePointer(
                                      child: RepaintBoundary(
                                        child: AnimatedBuilder(
                                          animation: _transform,
                                          builder: (context, _) => CustomPaint(
                                            size: sceneSize,
                                            painter: SelectionPainter(
                                              path: _controller.selectedProvince?.path,
                                              scale: _transform.value
                                                  .getMaxScaleOnAxis(),
                                              wrapWidth: mapSize.width,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            ),
                          );
                        },
                      ),
                    ),
                    if (_controller.provinceById(_welcomeAt ?? '')
                        case final home?)
                      Positioned.fill(
                        child: ListenableBuilder(
                          listenable: _transform,
                          builder: (context, _) => _welcomeBox(home),
                        ),
                      ),
                    if (_popup != null)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: AnimatedBuilder(
                            animation: Listenable.merge([_popupAnim, _transform]),
                            builder: (context, _) => _popupWidget(_popup!),
                          ),
                        ),
                      ),
                    _attackAlert(),
                    _logButton(),
                    if (_players.value[_uid]?.insurgentIn == null)
                      _viewButton(),
                    if (_players.value[_uid]?.insurgentIn != null)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: Builder(builder: (context) {
                          final me = _players.value[_uid]!;
                          final hostId = me.insurgentIn!;
                          final hostState = _provinceStates.value[hostId];
                          final host = _players.value[hostState?.ownerId];
                          return InsurgencyPanel(
                            territoryName:
                                _controller.provinceById(hostId)?.name ??
                                    hostId,
                            hostName: host?.displayName,
                            hostColor: host?.color,
                            readyAt: me.overthrowReadyAt,
                            buildingLabel: hostState?.hasBuilding == true
                                ? hostState!.buildingLabel
                                : null,
                            onOverthrow: _overthrow,
                            onBuild: () => _openInsurgentBuild(hostId),
                          );
                        }),
                      ),
                    NotificationsButton(
                      controller: _notifs,
                      bottom: ConqueraSpace.md +
                          54 +
                          6 +
                          MediaQuery.of(context).padding.bottom,
                      onTap: _openNotifications,
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: AnimatedSize(
                        duration: const Duration(milliseconds: 160),
                        curve: Curves.easeOut,
                        alignment: Alignment.topCenter,
                        child: selected == null ||
                                _picking ||
                                _zoneHostId != null ||
                                (_panelHidden && aimId == null)
                            ? const SizedBox(width: double.infinity)
                            : CountryInfoPanel(
                                name: selected.name,
                                ownerName: selectedOwner?.displayName ??
                                    (selectedState?.ownerId != null
                                        ? 'Unknown player'
                                        : null),
                                ownerColor: selectedOwner?.color,
                                power: _canSee(selected.id)
                                    ? '${(selectedState?.troops ?? 0).floor()}'
                                    : '?',
                                building: _canSeeBuilding(selected.id)
                                    ? (selectedState?.buildingLabel ?? 'None')
                                    : '?',
                                onClose: aimId == null
                                    ? () => setState(() => _panelHidden = true)
                                    : _controller.clearSelection,
                                onOpenDetails: () => _openDetails(selected),
                                insurgency: _spottedInsurgencies()
                                    .contains(selected.id),
                                isEnemy: isEnemy,
                                isUnclaimed: isUnclaimed,
                                canAttack: canAttack,
                                canSplit: canSplit,
                                attackReadyAt: attackReadyAt,
                                onAttack: () => _openAttack(selected),
                                onClaim: () => _claim(selected),
                                onAbandon: aimId == null &&
                                        selectedState?.ownerId == _uid &&
                                        selectedState?.hasBuilding == false &&
                                        _ownedTerritories > 1
                                    ? () => _abandon(selected)
                                    : null,
                                claimPrice:
                                    GameRules.claimCostFor(_ownedTerritories),
                                claimAffordable: () =>
                                    (_players.value[_uid]
                                            ?.goldAt(ServerClock.now()) ??
                                        0) >=
                                    GameRules.claimCostFor(_ownedTerritories),
                                useIcon: selectedState?.ownerId == _uid
                                    ? GameRules.buildingById(
                                        selectedState!.buildingType,
                                      )?.useIcon
                                    : null,
                                useColor: selectedState?.buildingType == 'port'
                                    ? GameRules.portColor
                                    : selectedState?.buildingType ==
                                            'chokepoint'
                                        ? GameRules.gateColor
                                        : selectedState?.buildingType ==
                                                'spy_networker'
                                            ? GameRules.spyColor
                                        : selectedState?.buildingType ==
                                                'export_tracker'
                                            ? GameRules.exportColor
                                        : selectedState?.buildingType ==
                                                'directional_radar'
                                            ? ConqueraColors.accent
                                        : selectedState?.isNavalBase == true
                                        ? GameRules.navyColor
                                        : ConqueraColors.danger,
                                useReadyAt: selectedState?.isNavalBase == true
                                    ? null
                                    : selectedState?.buildingType ==
                                            'directional_radar'
                                        ? selectedState?.turnReadyAt
                                        : selectedState?.missileReadyAt,
                                useCost: GameRules.missileRadiusOf(
                                          selectedState?.buildingType ?? '',
                                        ) >
                                        0
                                    ? _missileCostOf(selected.id)
                                    : null,
                                useEnabled: selectedState?.isNavalBase == true ||
                                        selectedState?.buildingType == 'port' ||
                                        selectedState?.buildingType ==
                                            'chokepoint' ||
                                        selectedState?.buildingType ==
                                            'spy_networker' ||
                                        selectedState?.buildingType ==
                                            'export_tracker' ||
                                        selectedState?.buildingType ==
                                            'directional_radar'
                                    ? true
                                    : (_players.value[_uid]
                                                ?.goldAt(ServerClock.now()) ??
                                            0) >=
                                        _missileCostOf(selected.id),
                                onUse: () => _useBuilding(selected, selectedState),
                                useCancel:
                                    _missileSiloId != null || _navalBaseId != null,
                                onUseCancel: _cancelMissile,
                              ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          WorldSidebar(
            open: _sidebarOpen,
            startOnLog: _sidebarLog,
            worldId: widget.gameId,
            onClose: () => setState(() => _sidebarOpen = false),
            players: _players,
            provinces: _provinceStates,
            myUid: _uid,
            firestore: _firestore,
            provinceNames: _provinceNames,
            onOpenUpdates: _openUpdates,
            onOpenLog: _openLog,
            onOpenHowToPlay: _openHowToPlay,
          ),
          if (_picking || _players.value[_uid]?.insurgentIn != null)
            _rebelCard(),
          Positioned.fill(
            child: Offstage(
              offstage: _picking,
              child: DeathOverlay(
              players: _players,
              provinces: _provinceStates,
              ready: _dataReady,
              myUid: _uid,
              provinceName: (id) => _controller.provinceById(id)?.name ?? id,
              loadLastInvasion: () =>
                  _firestore.lastInvasion(gameId: widget.gameId, uid: _uid),
              onRespawn: _respawn,
              onInsurgency: _openInsurgencyPicker,
              mapFull: _mapFull,
              onQuit: _quit,
              ),
            ),
          ),
          if (widget.loader case final loader? when !_loaderGone)
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: _revealed.isCompleted ? 0 : 1,
                duration: const Duration(milliseconds: 350),
                onEnd: () => setState(() => _loaderGone = true),
                child: ColoredBox(
                  color: loader.background,
                  child: Center(
                    child: LoadingRing(
                      from: 0.75,
                      progress: _loadProgress,
                      color: loader.accent,
                      track: loader.track,
                    ),
                  ),
                ),
              ),
            ),
        ],
    );
  }
}

/// Text floating above an attacked territory: [lead] in ink, then the
/// territory [name] in the attacker's color.
class _Popup {
  final Offset anchor;

  /// The player named first ("Alex annexed Peru"). Null = no subject.
  final String? subject;
  final String lead;
  final String name;
  final Color nameColor;

  const _Popup({
    required this.anchor,
    this.subject,
    required this.lead,
    required this.name,
    required this.nameColor,
  });
}