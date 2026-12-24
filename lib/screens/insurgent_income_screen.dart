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

/// The income screen of an insurgent: what the hideouts and the bordering
/// territories earn, and the insurgency's costs and timers.
class InsurgentIncomeScreen extends StatefulWidget {
  final String uid;
  final ValueListenable<Map<String, PlayerState>> players;
  final ValueListenable<Map<String, ProvinceState>> provinces;
  final Map<String, String> provinceNames;
  final Set<String> Function(String id) neighborsOf;

  const InsurgentIncomeScreen({
    super.key,
    required this.uid,
    required this.players,
    required this.provinces,
    required this.provinceNames,
    required this.neighborsOf,
  });

  @override
  State<InsurgentIncomeScreen> createState() => _InsurgentIncomeScreenState();
}

class _InsurgentIncomeScreenState extends State<InsurgentIncomeScreen> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  static String _num(double v) => v
      .toStringAsFixed(4)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');

  static String _left(DateTime? at) {
    if (at == null) return '—';
    final d = at.difference(ServerClock.now());
    if (d <= Duration.zero) return 'Ready';
    return '${d.inHours}h ${d.inMinutes % 60}m ${d.inSeconds % 60}s';
  }

  double _earns(ProvinceState p, bool hideout) {
    if (!hideout && p.insurgentBuilt) return 0;
    final def = GameRules.buildingById(p.buildingType);
    if (def == null) return 0;
    if (def.id == 'port' || def.id == 'chokepoint') return p.tradeIncome;
    return def.incomeFor(p.trades, p.id);
  }

  TextStyle get _label => ConqueraText.label;

  TextStyle get _figure => ConqueraText.value.copyWith(
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  TextStyle get _sectionTitle => ConqueraText.label.copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        letterSpacing: 1.0,
      );

  static String _signed(double v) => '${v < 0 ? '-' : '+'}${_num(v.abs())}';

  /// A titled block separated from the previous one by a thin line.
  Widget _section(String title, {Widget? trailing, required Widget child}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: ConqueraSpace.lg),
        Divider(height: 1, color: ConqueraColors.divider),
        const SizedBox(height: ConqueraSpace.md),
        Row(
          children: [
            Expanded(child: Text(title, style: _sectionTitle)),
            if (trailing != null) trailing,
          ],
        ),
        const SizedBox(height: 14),
        child,
      ],
    );
  }

  Widget _row(String label, Widget value) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          children: [
            Expanded(child: Text(label, style: ConqueraText.value)),
            value,
          ],
        ),
      );

  Widget _bar(double share) => ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: LinearProgressIndicator(
          value: share.clamp(0.0, 1.0),
          minHeight: 3,
          color: ConqueraColors.accent,
          backgroundColor: ConqueraColors.divider,
        ),
      );

  Widget _hero(double perSec, double gold) {
    final big = ConqueraText.figure.copyWith(fontSize: 46, height: 1.0);
    Widget stat(String title, Widget value) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: _label.copyWith(fontSize: 10.5)),
              const SizedBox(height: 3),
              value,
            ],
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('NET INCOME RATE', style: _sectionTitle),
        const SizedBox(height: 10),
        Row(
          children: [
            const GoldIcon(size: 32),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                _signed(perSec * 3600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: big,
              ),
            ),
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(top: 18),
              child: Text('/ hour', style: _label),
            ),
          ],
        ),
        const SizedBox(height: ConqueraSpace.md),
        Row(
          children: [
            stat('PER DAY', Text(_signed(perSec * 86400), style: _figure)),
            stat('PER MIN', Text(_signed(perSec * 60), style: _figure)),
            stat('PER SEC', Text(_signed(perSec), style: _figure)),
            stat(
              'IN BANK',
              Row(
                children: [
                  const GoldIcon(size: 14),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      '${gold.floor()}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _figure,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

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
                    'Income',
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
    final me = widget.players.value[widget.uid];
    if (me == null || me.insurgentIn == null) {
      return Center(
        child: Text('Your insurgency has ended.', style: ConqueraText.value),
      );
    }
    final all = widget.provinces.value;
    final zones = me.insurgentZones;
    final ids = {
      ...zones,
      for (final z in zones) ...widget.neighborsOf(z),
    };
    final earners = [
      for (final id in ids)
        if (all[id] case final p?)
          if (zones.contains(id) || _earns(p, false) > 0)
            (p, _earns(p, zones.contains(id))),
    ]..sort((a, b) => b.$2.compareTo(a.$2));

    var inside = 0.0, outside = 0.0, top = 0.0;
    for (final (p, v) in earners) {
      zones.contains(p.id) ? inside += v : outside += v;
      if (v > top) top = v;
    }
    final sum = inside + outside;
    final gold = me.goldAt(ServerClock.now());
    final cost = GameRules.insurgencyExpandCost;

    Widget value(String text) => Text(text, style: _figure);

    Widget source(String name, double v) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _row(name, value('${_signed(v * 3600)}/hr')),
              _bar(sum > 0 ? v / sum : 0),
            ],
          ),
        );

    Widget territory(int n, ProvinceState p, double v) {
      final owner = widget.players.value[p.ownerId]?.displayName ?? 'Unclaimed';
      final detail = [
        zones.contains(p.id) ? 'hideout' : 'bordering',
        owner,
        if (p.hasBuilding) p.buildingLabel.toLowerCase(),
      ].join(', ');
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 26,
                  child: Text('$n',
                      style: _label.copyWith(fontWeight: FontWeight.w600)),
                ),
                Expanded(
                  child: Text(
                    widget.provinceNames[p.id] ?? p.id,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ConqueraText.value,
                  ),
                ),
                Text(
                  v > 0 ? '${_signed(v * 3600)}/hr' : '0/hr',
                  style: _figure.copyWith(
                    color: v > 0 ? ConqueraColors.success : null,
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 26, top: 5, bottom: 6),
              child: Text(detail, style: _label.copyWith(fontSize: 11.5)),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 26),
              child: _bar(top > 0 ? v / top : 0),
            ),
          ],
        ),
      );
    }

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            ConqueraSpace.md,
            ConqueraSpace.md,
            ConqueraSpace.md,
            ConqueraSpace.xl,
          ),
          children: [
            _hero(me.goldRate, gold),
            _section(
              'INSURGENCY',
              trailing: Text(
                '${zones.length} of ${GameRules.insurgencyMaxZones} hideouts',
                style: _label,
              ),
              child: Column(
                children: [
                  _row('Expansion cost',
                      GoldAmount(cost, style: _figure)),
                  _row('Expansions you can afford', value('${gold ~/ cost}')),
                  _row('Manual overthrow',
                      value(_left(me.overthrowReadyAt))),
                  _row(
                    'Automatic overthrow',
                    value(_left(
                        me.insurgentSince?.add(GameRules.autoOverthrowDelay))),
                  ),
                ],
              ),
            ),
            _section(
              'SOURCES',
              child: Column(
                children: [
                  source('Hideouts', inside),
                  source('Bordering territories', outside),
                ],
              ),
            ),
            _section(
              'TERRITORIES BY INCOME',
              trailing: Text('${earners.length}', style: _label),
              child: Column(
                children: [
                  for (var i = 0; i < earners.length; i++)
                    territory(i + 1, earners[i].$1, earners[i].$2),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}