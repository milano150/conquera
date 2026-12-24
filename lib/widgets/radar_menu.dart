import 'dart:async';

import 'package:flutter/material.dart';

import '../config/game_rules.dart';
import '../models/province_state.dart';
import '../services/radar_service.dart';
import '../services/server_clock.dart';
import '../theme/conquera_theme.dart';

/// The window of a directional radar: aim it on a compass.
class RadarMenu extends StatefulWidget {
  final String gameId;
  final String uid;
  final String baseId;
  final String baseName;
  final ValueNotifier<Map<String, ProvinceState>> provinceStates;

  const RadarMenu({
    super.key,
    required this.gameId,
    required this.uid,
    required this.baseId,
    required this.baseName,
    required this.provinceStates,
  });

  @override
  State<RadarMenu> createState() => _RadarMenuState();
}

class _RadarMenuState extends State<RadarMenu> {
  final RadarService _radars = RadarService();

  /// Picked on the compass but not set yet.
  int? _choice;
  bool _busy = false;
  String? _error;

  /// Keeps the cooldown countdown moving.
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  Future<void> _set(int direction) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      error = await _radars.turn(
        gameId: widget.gameId,
        uid: widget.uid,
        baseId: widget.baseId,
        direction: direction,
      );
    } catch (_) {
      error = 'Something went wrong. Try again.';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
      if (error == null) _choice = null;
    });
  }

  static String _time(Duration d) {
    final s = (d.inMilliseconds / 1000).ceil();
    if (s >= 3600) return '${s ~/ 3600}h ${(s % 3600) ~/ 60}m';
    if (s >= 60) return '${s ~/ 60}m ${s % 60}s';
    return '${s}s';
  }

  List<Widget> _content() {
    final base = widget.provinceStates.value[widget.baseId];
    if (base == null ||
        base.ownerId != widget.uid ||
        base.buildingType != GameRules.directionalRadar.id) {
      return [
        Text('This radar is no longer yours.', style: ConqueraText.value),
      ];
    }
    final ready = base.turnReadyAt;
    final now = ServerClock.now();
    final wait = ready != null && now.isBefore(ready)
        ? ready.difference(now)
        : null;
    final current = base.direction;
    final choice = wait == null && _choice != current ? _choice : null;

    return [
      Center(
        child: _Compass(
          current: current,
          choice: choice,
          onPick: wait != null || _busy
              ? null
              : (d) => setState(() => _choice = d),
        ),
      ),
      const SizedBox(height: ConqueraSpace.md),
      SizedBox(
        height: 46,
        child: OutlinedButton(
          onPressed: choice == null || _busy ? null : () => _set(choice),
          child: Text(
            wait != null
                ? 'Turn again in ${_time(wait)}'
                : choice == null
                    ? 'Set direction'
                    : 'Set ${GameRules.directionNames[choice].toLowerCase()}',
          ),
        ),
      ),
      if (_error != null) ...[
        const SizedBox(height: ConqueraSpace.sm),
        Text(_error!,
            style: ConqueraText.label.copyWith(color: ConqueraColors.danger)),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: ConqueraColors.surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(ConqueraSpace.md),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: ConqueraColors.divider),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(ConqueraSpace.md),
          child: ValueListenableBuilder(
            valueListenable: widget.provinceStates,
            builder: (context, _, __) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.baseName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ConqueraText.title,
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      tooltip: 'Close',
                      icon: const Icon(Icons.close, size: 20),
                      color: ConqueraColors.muted,
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
                const SizedBox(height: ConqueraSpace.md),
                ..._content(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 8 hollow buttons around the radar. The direction it faces now is outlined
/// in blue, the one being picked in the ink color.
class _Compass extends StatelessWidget {
  final int? current;
  final int? choice;

  /// Null greys the compass out.
  final ValueChanged<int>? onPick;

  const _Compass({
    required this.current,
    required this.choice,
    required this.onPick,
  });

  static const List<IconData> _arrows = [
    Icons.north,
    Icons.north_east,
    Icons.east,
    Icons.south_east,
    Icons.south,
    Icons.south_west,
    Icons.west,
    Icons.north_west,
  ];

  /// The directions as laid out on screen; -1 is the radar in the middle.
  static const List<List<int>> _grid = [
    [7, 0, 1],
    [6, -1, 2],
    [5, 4, 3],
  ];

  Widget _cell(int d) {
    if (d < 0) {
      return Icon(GameRules.directionalRadar.icon,
          size: 26, color: ConqueraColors.muted);
    }
    final facing = d == current;
    final picked = d == choice;
    final color = facing
        ? ConqueraColors.accent
        : picked || onPick != null
            ? ConqueraColors.ink
            : ConqueraColors.muted;
    return OutlinedButton(
      onPressed: onPick == null ? null : () => onPick!(d),
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        disabledForegroundColor: color,
        side: BorderSide(
          color: facing || picked ? color : ConqueraColors.divider,
          width: facing || picked ? 2 : 1,
        ),
        minimumSize: const Size(56, 56),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Icon(
        _arrows[d],
        size: 22,
        semanticLabel: GameRules.directionNames[d],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final row in _grid)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final d in row)
                Padding(
                  padding: const EdgeInsets.all(ConqueraSpace.xs),
                  child: SizedBox(width: 56, height: 56, child: _cell(d)),
                ),
            ],
          ),
      ],
    );
  }
}
