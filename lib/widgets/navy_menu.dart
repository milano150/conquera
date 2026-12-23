import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../config/game_rules.dart';
import '../models/player_state.dart';
import '../models/province_state.dart';
import '../painters/fleet_painter.dart';
import '../services/firestore_service.dart';
import '../services/server_clock.dart';
import '../services/sfx.dart';
import '../theme/conquera_theme.dart';
import 'player_tag.dart';
import 'province_detail_dialog.dart' show ActionRow, AmountSlider;

/// The naval base menu: the fleet's status, adding navy, sending the fleet
/// and calling it back. Pops `true` when the player wants to pick a target.
class NavyMenu extends StatefulWidget {
  final String gameId;
  final String uid;
  final String baseId;
  final String baseName;
  final Set<String> neighborIds;
  final Map<String, String> provinceNames;
  final ValueListenable<Map<String, ProvinceState>> provinceStates;
  final ValueListenable<Map<String, PlayerState>> players;
  final FirestoreService firestore;

  /// False when no coastal territory is in range.
  final bool hasTargets;

  const NavyMenu({
    super.key,
    required this.gameId,
    required this.uid,
    required this.baseId,
    required this.baseName,
    required this.neighborIds,
    required this.provinceNames,
    required this.provinceStates,
    required this.players,
    required this.firestore,
    this.hasTargets = true,
  });

  @override
  State<NavyMenu> createState() => _NavyMenuState();
}

class _NavyMenuState extends State<NavyMenu> {
  Timer? _ticker;
  int _power = 1;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Countdowns and gold both move by the second.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, {String? sound}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (sound != null) Sfx.play(sound);
    } on GameActionException catch (e) {
      _error = e.message;
    } catch (e) {
      debugPrint('Navy action failed: $e');
      _error = 'Something went wrong. Try again.';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _addNavy(int power) => _run(() async {
        await widget.firestore.recruitNavy(
          gameId: widget.gameId,
          provinceId: widget.baseId,
          uid: widget.uid,
          unit: UnitDef(
            id: 'navy',
            name: 'Navy',
            power: power,
            cost: power * GameRules.navyGoldPerPower,
          ),
          neighborIds: widget.neighborIds,
        );
        _power = 1;
      }, sound: 'reinforce');

  Future<void> _abort() => _run(() => widget.firestore.abortFleet(
        gameId: widget.gameId,
        uid: widget.uid,
        baseId: widget.baseId,
      ));

  static String _clock(Duration d) {
    final s = math.max(0, (d.inMilliseconds / 1000).ceil());
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  Widget _position(Fleet? fleet, DateTime now) {
    var badge = 'IN PORT';
    String? place;
    var color = ConqueraColors.muted;
    Duration? left;
    if (fleet != null && fleet.returnAt != null) {
      badge = 'HOMEBOUND';
      color = ConqueraColors.success;
      left = fleet.returnAt!.difference(now);
    } else if (fleet != null && fleet.isStationed(now)) {
      final name = widget.provinceNames[fleet.targetId] ?? fleet.targetId;
      badge = 'ON STATION';
      place = name;
      color = ConqueraColors.danger;
    } else if (fleet != null) {
      badge = 'EN ROUTE';
      color = GameRules.navyColor;
      left = fleet.arriveAt.difference(now);
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: ConqueraColors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: color),
                ),
                child: Text(
                  badge,
                  style: ConqueraText.label.copyWith(
                    color: color,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1,
                  ),
                ),
              ),
              if (place != null) ...[
                const SizedBox(width: ConqueraSpace.sm),
                Expanded(
                  child: Text(
                    place,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ConqueraText.value,
                  ),
                ),
              ] else
                const Spacer(),
              if (left != null)
                Text('ETA ${_clock(left)}', style: ConqueraText.value),
            ],
          ),
          const SizedBox(height: ConqueraSpace.sm),
          SizedBox(
            height: 28,
            child: CustomPaint(
              painter: VoyageTrackPainter(
                progress: fleet?.progress(now) ?? 0,
                returning: fleet?.returnAt != null,
                color:
                    widget.players.value[widget.uid]?.color ?? color,
              ),
            ),
          ),
        ],
      ),
    );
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
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(ConqueraSpace.md),
          child: ValueListenableBuilder<Map<String, ProvinceState>>(
            valueListenable: widget.provinceStates,
            builder: (context, states, _) => _content(states),
          ),
        ),
      ),
    );
  }

  Widget _content(Map<String, ProvinceState> states) {
    final base = states[widget.baseId];
    if (base == null || base.ownerId != widget.uid || !base.isNavalBase) {
      return Text('This naval base is no longer yours.',
          style: ConqueraText.value);
    }
    final now = ServerClock.now();
    final fleet = base.awayFleet(now);
    final docked = fleet == null;

    final capacity = GameRules.maxNavyFor(GameRules.shipyardCount([
      for (final id in widget.neighborIds)
        if (states[id]?.ownerId == widget.uid) states[id]!.buildingType,
    ]));
    final price = GameRules.navyGoldPerPower;
    final gold = widget.players.value[widget.uid]?.goldAt(now) ?? 0;
    final room = math.max(0, (capacity - base.navy).ceil());
    final maxBuy = docked ? math.min(gold ~/ price, room) : 0;
    final power = maxBuy < 1 ? 0 : _power.clamp(1, maxBuy).toInt();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${widget.baseName} naval base',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ConqueraText.title,
        ),
        const SizedBox(height: ConqueraSpace.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              '${base.navy.floor()}',
              style: ConqueraText.figure.copyWith(color: GameRules.navyColor),
            ),
            Text(' / ${capacity.floor()}', style: ConqueraText.label),
            const SizedBox(width: ConqueraSpace.sm),
            Text('navy', style: ConqueraText.label),
          ],
        ),
        const SizedBox(height: ConqueraSpace.sm),
        AmountSlider(
          value: power,
          max: maxBuy,
          goldPerPower: price,
          unit: 'navy',
          color: GameRules.navyColor,
          onChanged: _busy ? null : (v) => setState(() => _power = v),
        ),
        const SizedBox(height: ConqueraSpace.sm),
        ActionRow(
          info: !docked
              ? 'Fleet is away'
              : (room < 1 ? 'Navy is full' : ''),
          unaffordable: docked && room >= 1 && maxBuy < 1,
          button: SfxSilent(
            child: OutlinedButton(
              onPressed:
                  power >= 1 && !_busy ? () => _addNavy(power) : null,
              child: const Text('Add navy'),
            ),
          ),
        ),
        const SizedBox(height: ConqueraSpace.md),
        Divider(height: 1, color: ConqueraColors.divider),
        const SizedBox(height: ConqueraSpace.md),
        Text('Current position', style: ConqueraText.name),
        const SizedBox(height: ConqueraSpace.sm),
        _position(fleet, now),
        if (docked && !widget.hasTargets) ...[
          const SizedBox(height: ConqueraSpace.xs),
          Text('No coastal territory in reach', style: ConqueraText.label),
        ],
        const SizedBox(height: ConqueraSpace.md),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            OutlinedButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
            const Spacer(),
            OutlinedButton(
              onPressed: fleet != null && fleet.returnAt == null && !_busy
                  ? _abort
                  : null,
              style: fleet != null && fleet.returnAt == null && !_busy
                  ? OutlinedButton.styleFrom(
                      foregroundColor: ConqueraColors.success,
                      side: BorderSide(color: ConqueraColors.success),
                    )
                  : null,
              child: const Text('Bring back'),
            ),
            const SizedBox(width: ConqueraSpace.sm),
            OutlinedButton(
              onPressed: docked &&
                      widget.hasTargets &&
                      GameRules.canAct(base.navy) &&
                      !_busy
                  ? () => Navigator.of(context).pop(true)
                  : null,
              style: docked &&
                      widget.hasTargets &&
                      GameRules.canAct(base.navy) &&
                      !_busy
                  ? OutlinedButton.styleFrom(
                      foregroundColor: GameRules.navyColor,
                      side: BorderSide(color: GameRules.navyColor),
                    )
                  : null,
              child: const Text('Send navy'),
            ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: ConqueraSpace.sm),
          Text(
            _error!,
            style: ConqueraText.label.copyWith(color: ConqueraColors.danger),
          ),
        ],
      ],
    );
  }
}

/// Asks before the fleet sails, showing how long the trip takes. Pops `true`
/// once the fleet is on its way.
class SendFleetDialog extends StatefulWidget {
  final String targetName;
  final Duration travel;
  final Future<void> Function() send;

  /// Who holds the target; null = unclaimed.
  final String? ownerName;
  final Color? ownerColor;

  const SendFleetDialog({
    super.key,
    required this.targetName,
    required this.travel,
    required this.send,
    this.ownerName,
    this.ownerColor,
  });

  @override
  State<SendFleetDialog> createState() => _SendFleetDialogState();
}

class _SendFleetDialogState extends State<SendFleetDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _confirm() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.send();
      if (mounted) Navigator.of(context).pop(true);
      return;
    } on GameActionException catch (e) {
      _error = e.message;
    } catch (e) {
      debugPrint('Sending fleet failed: $e');
      _error = 'Something went wrong. Try again.';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final secs = widget.travel.inSeconds;
    final time = '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
    Widget row(String label, Widget value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Text(label, style: ConqueraText.label),
              const SizedBox(width: ConqueraSpace.md),
              Expanded(
                child: Align(alignment: Alignment.centerRight, child: value),
              ),
            ],
          ),
        );

    return Dialog(
      backgroundColor: ConqueraColors.surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(ConqueraSpace.md),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: ConqueraColors.divider),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(ConqueraSpace.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Send fleet', style: ConqueraText.label),
              Text(
                widget.targetName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ConqueraText.title,
              ),
              const SizedBox(height: ConqueraSpace.sm),
              Divider(height: 1, color: ConqueraColors.divider),
              row(
                'Owner',
                PlayerTag(
                  name: widget.ownerName ?? 'Unclaimed',
                  color: widget.ownerColor,
                ),
              ),
              Divider(height: 1, color: ConqueraColors.divider),
              row('Arrives in', Text(time, style: ConqueraText.value)),
              Divider(height: 1, color: ConqueraColors.divider),
              if (_error != null) ...[
                const SizedBox(height: ConqueraSpace.sm),
                Text(
                  _error!,
                  style: ConqueraText.label
                      .copyWith(color: ConqueraColors.danger),
                ),
              ],
              const SizedBox(height: ConqueraSpace.md),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => Navigator.of(context).pop(false),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: ConqueraSpace.sm),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy ? null : _confirm,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: GameRules.navyColor,
                        side: BorderSide(color: GameRules.navyColor),
                      ),
                      child: const Text('Send'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
