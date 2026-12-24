import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../config/game_rules.dart';
import '../models/player_state.dart';
import '../models/province_state.dart';
import '../services/server_clock.dart';
import '../theme/conquera_theme.dart';
import '../widgets/gold_amount.dart';

/// A player's profile: avatar, name, rank and a set of live stats (land,
/// power, gold, buildings), all computed from the world data already on the
/// map screen, so it updates on its own.
class ProfileScreen extends StatefulWidget {
  final String uid;
  final ValueListenable<Map<String, PlayerState>> players;
  final ValueListenable<Map<String, ProvinceState>> provinces;

  /// province id -> country name.
  final Map<String, String> provinceNames;

  /// How many territories the world has in total.
  final int totalTerritories;

  const ProfileScreen({
    super.key,
    required this.uid,
    required this.players,
    required this.provinces,
    required this.provinceNames,
    required this.totalTerritories,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // Gold ticks up and cooldowns count down.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  // --- Formatting ----------------------------------------------------------

  static String _thousands(num value) {
    final digits = value.floor().toString();
    final b = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) b.write(',');
      b.write(digits[i]);
    }
    return b.toString();
  }

  // --- Build ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: ConqueraColors.land,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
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
                    color: ConqueraColors.ink,
                  ),
                  Text(
                    'Profile',
                    style: ConqueraText.title.copyWith(fontSize: 22),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: ConqueraColors.divider),
            Expanded(
              child: ListenableBuilder(
                listenable:
                    Listenable.merge([widget.players, widget.provinces]),
                builder: (context, _) => _content(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _content() {
    final players = widget.players.value;
    final me = players[widget.uid];
    if (me == null) return const SizedBox.shrink();

    final now = ServerClock.now();
    final all = widget.provinces.value.values;
    final mine = all.where((p) => p.ownerId == widget.uid).toList()
      ..sort((a, b) => b.troops.compareTo(a.troops));

    final land = mine.length;
    final total = widget.totalTerritories;
    final share = total > 0 ? land / total : 0.0;
    final power = mine.fold<double>(0, (s, p) => s + p.troops);
    final gold = me.goldAt(now);

    final buildingCounts = <BuildingDef, int>{};
    for (final p in mine) {
      final def = GameRules.buildingById(p.buildingType);
      if (def != null && p.hasBuilding) {
        buildingCounts[def] = (buildingCounts[def] ?? 0) + 1;
      }
    }
    final buildingTotal =
        buildingCounts.values.fold<int>(0, (s, n) => s + n);

    final buildings = buildingCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final maxTroops = mine.isEmpty ? 1.0 : mine.first.troops.toDouble();

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(ConqueraSpace.md,
              ConqueraSpace.md, ConqueraSpace.md, ConqueraSpace.xl),
          children: [
            _hero(me, gold, land, power, buildingTotal),
            _section(
              'WORLD SHARE',
              trailing: Text('$land / $total', style: ConqueraText.label),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _thinBar(share, me.color),
                  const SizedBox(height: 6),
                  Text(
                    '${(share * 100).toStringAsFixed(1)}% of the world',
                    style: ConqueraText.label,
                  ),
                ],
              ),
            ),
            _section(
              'BUILDINGS',
              trailing: Text('$buildingTotal', style: ConqueraText.label),
              child: buildings.isEmpty
                  ? Text('Nothing built yet.', style: ConqueraText.label)
                  : Column(
                      children: [
                        for (final e in buildings)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Row(
                              children: [
                                Icon(e.key.icon,
                                    size: 16, color: ConqueraColors.ink),
                                const SizedBox(width: 10),
                                Expanded(
                                    child: Text(e.key.name,
                                        style: ConqueraText.value)),
                                Text('${e.value}', style: _num),
                              ],
                            ),
                          ),
                      ],
                    ),
            ),
            _section(
              'TERRITORIES BY POWER',
              trailing: Text('$land', style: ConqueraText.label),
              child: mine.isEmpty
                  ? Text('No territories yet.', style: ConqueraText.label)
                  : Column(
                      children: [
                        for (var i = 0; i < mine.length; i++) ...[
                          if (i > 0) const SizedBox(height: 14),
                          _territoryRow(i + 1, mine[i], me.color, maxTroops),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  // --- Pieces --------------------------------------------------------------

  TextStyle get _num => ConqueraText.value.copyWith(
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  TextStyle get _caps => ConqueraText.label.copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        letterSpacing: 1.0,
      );

  Widget _section(String title, {Widget? trailing, required Widget child}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: ConqueraSpace.lg),
        Divider(height: 1, color: ConqueraColors.divider),
        const SizedBox(height: ConqueraSpace.md),
        Row(
          children: [
            Expanded(child: Text(title, style: _caps)),
            if (trailing != null) trailing,
          ],
        ),
        const SizedBox(height: 14),
        child,
      ],
    );
  }

  Widget _hero(
      PlayerState me, double gold, int land, double power, int buildings) {
    final initial = me.displayName.isEmpty
        ? '?'
        : me.displayName.characters.first.toUpperCase();
    Widget stat(String label, Widget value) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: ConqueraText.label.copyWith(fontSize: 10.5)),
              const SizedBox(height: 3),
              value,
            ],
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: me.color,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: ConqueraColors.ink),
              ),
              child: Text(initial,
                  style: ConqueraText.title
                      .copyWith(fontSize: 30, color: Colors.white)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('COMMANDER', style: _caps),
                  Text(me.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ConqueraText.title.copyWith(fontSize: 30)),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: ConqueraSpace.lg),
        Text('TOTAL POWER', style: _caps),
        const SizedBox(height: 6),
        Text(_thousands(power),
            style: ConqueraText.figure.copyWith(fontSize: 46, height: 1.0)),
        const SizedBox(height: ConqueraSpace.md),
        Row(
          children: [
            stat('TERRITORIES', Text('$land', style: _num)),
            stat('BUILDINGS', Text('$buildings', style: _num)),
            stat(
              'IN BANK',
              Row(
                children: [
                  const GoldIcon(size: 14),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(_thousands(gold),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _num),
                  ),
                ],
              ),
            ),
            stat(
              'PER HOUR',
              Text(
                '${me.goldRate < 0 ? '-' : '+'}'
                '${_thousands(me.goldRate.abs() * 3600)}',
                style: _num,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _thinBar(double fraction, Color color) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: SizedBox(
        height: 5,
        child: Stack(
          children: [
            Positioned.fill(
                child: ColoredBox(
                    color: ConqueraColors.divider.withAlpha(110))),
            FractionallySizedBox(
              widthFactor: fraction.clamp(0.0, 1.0).toDouble(),
              heightFactor: 1,
              child: ColoredBox(color: color),
            ),
          ],
        ),
      ),
    );
  }

  Widget _territoryRow(int n, ProvinceState p, Color color, double max) {
    final def = p.hasBuilding ? GameRules.buildingById(p.buildingType) : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            SizedBox(width: 26, child: Text('$n', style: ConqueraText.label)),
            Expanded(
              child: Text(widget.provinceNames[p.id] ?? p.id,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ConqueraText.value),
            ),
            if (def != null) ...[
              Icon(def.icon, size: 16, color: ConqueraColors.muted),
              const SizedBox(width: 10),
            ],
            Text(_thousands(p.troops), style: _num),
          ],
        ),
        const SizedBox(height: 5),
        Padding(
          padding: const EdgeInsets.only(left: 26),
          child: _thinBar(max <= 0 ? 0 : p.troops / max, color),
        ),
      ],
    );
  }
}
