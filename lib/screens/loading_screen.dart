import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../config/dev_session.dart';
import '../config/recent_worlds.dart';
import '../config/saved_world.dart';
import '../config/world_maps.dart';
import '../services/firestore_service.dart';
import '../state/map_controller.dart';
import '../theme/conquera_theme.dart';
import '../widgets/fade_route.dart';
import '../widgets/light_screens_observer.dart';
import '../widgets/loading_ring.dart';
import '../services/server_clock.dart';
import 'home_screen.dart';
import 'map_screen.dart';
import 'waiting_screen.dart';

/// Shown while a world opens. It does the heavy work first (map parsing,
/// borders, the world's first data from Firestore), then hands over to the map
/// screen, which keeps the same loader up until the map is drawn.
class LoadingScreen extends StatefulWidget {
  final String gameId;

  /// A country to center the camera on (the one the player just spawned in).
  final String? focusProvinceId;

  /// True when the countdown just ended: the map flies in to the player's
  /// empire when it opens.
  final bool introFlight;

  /// True when the app starts with the saved world: first checks that the
  /// world still exists and the player is still in it. If not, this screen
  /// closes and the home screen underneath is shown.
  final bool validate;

  /// True for "Back to lobby": no world to load, it just plays and then
  /// opens the home (PLAY) screen.
  final bool toHome;

  const LoadingScreen({
    super.key,
    required this.gameId,
    this.focusProvinceId,
    this.introFlight = false,
    this.validate = false,
  }) : toHome = false;

  const LoadingScreen.toHome({super.key})
      : gameId = '',
        focusProvinceId = null,
        introFlight = false,
        validate = false,
        toHome = true;

  @override
  State<LoadingScreen> createState() => _LoadingScreenState();
}

class _LoadingScreenState extends State<LoadingScreen> {
  /// How long "Back to lobby" plays (it has nothing to load).
  static const Duration _lobbyTime = Duration(milliseconds: 900);

  /// Heavy work waits for the screen's own fade-in to finish.
  static const Duration _settle = Duration(milliseconds: 750);

  /// How far the loading bar has got, 0..1.
  double _progress = 0.1;

  void _advance(double value) {
    if (mounted && value > _progress) setState(() => _progress = value);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  /// Network part. Returns false when the saved world can't be opened.
  Future<bool> _fetch() async {
    final service = FirestoreService();
    final id = widget.gameId;
    try {
      if (widget.validate) {
        final uid = DevSession.uid;
        if (!await service.worldExists(id)) return false;
        if (!await service.playerExists(gameId: id, uid: uid)) return false;
        try {
          await service.reconcileIncome(gameId: id, uid: uid);
        } catch (e) {
          debugPrint('Income reconcile failed: $e');
        }
      }
      // Pull the latest state from the server before the map is shown.
      try {
        await service.syncWorld(gameId: id).timeout(const Duration(seconds: 8));
      } catch (e) {
        debugPrint('World sync failed: $e'); // offline: use the cache
      }
      // First snapshots land in Firestore's local cache, so the map's own
      // listeners get data on their first frame.
      await Future.wait<Object?>(<Future<Object?>>[
        service.watchProvinces(gameId: id).first,
        service.watchPlayers(gameId: id).first,
      ]).timeout(const Duration(seconds: 8), onTimeout: () => <Object?>[]);
    } catch (e) {
      debugPrint('Preloading world failed: $e');
    }
    return true;
  }

  Future<void> _load() async {
    if (widget.toHome) {
      _advance(1);
      await Future<void>.delayed(_lobbyTime);
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        FadeRoute<void>(
          settings: const RouteSettings(name: kLightRouteName),
          builder: (_) => const HomeScreen(),
        ),
      );
      return;
    }

    final network = _fetch(); // runs while the screen fades in
    await Future<void>.delayed(_settle);

    final String mapAsset;
    try {
      mapAsset = await WorldMaps.assetForGame(widget.gameId);
    } catch (e) {
      debugPrint('Reading the world\'s map failed: $e');
      if (mounted) Navigator.of(context).pop();
      return;
    }
    _advance(0.3);
    await MapController.preload(mapAsset);
    _advance(0.55);
    final ok = await network;
    _advance(0.75);
    if (!mounted) return;

    if (!ok) {
      await SavedWorld.clear();
      if (mounted) Navigator.of(context).pop(); // back to the home screen
      return;
    }

    await SavedWorld.save(widget.gameId); // reopen this world next launch
    await RecentWorlds.add(widget.gameId);
    if (!mounted) return;

    // A world that hasn't started yet: wait in the lobby until it does.
    try {
      final startsAt = await FirestoreService()
          .fetchStartingTime(gameId: widget.gameId)
          .timeout(const Duration(seconds: 8));
      if (startsAt != null && ServerClock.now().isBefore(startsAt)) {
        if (!mounted) return;
        Navigator.of(context).pushReplacement(
          FadeRoute<void>(
            settings: const RouteSettings(name: kLightRouteName),
            builder: (_) => WaitingScreen(gameId: widget.gameId),
          ),
        );
        return;
      }
    } catch (e) {
      debugPrint('Start time check failed: $e');
    }
    if (!mounted) return;

    // No transition: the map screen starts with an identical loader on top.
    // The colors are captured here because the theme changes under it.
    final background = ConqueraColors.land;
    final accent = ConqueraColors.accent;
    final track = ConqueraColors.divider;
    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        pageBuilder: (_, __, ___) => MapScreen(
          gameId: widget.gameId,
          assetPath: mapAsset,
          focusProvinceId: widget.focusProvinceId,
          introFlight: widget.introFlight,
          loader: (background: background, accent: accent, track: track),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: ConqueraColors.land,
      child: Center(
        child: LoadingRing(
          progress: _progress,
          color: ConqueraColors.accent,
          track: ConqueraColors.divider,
          duration: widget.toHome
              ? _lobbyTime
              : const Duration(milliseconds: 600),
        ),
      ),
    );
  }
}