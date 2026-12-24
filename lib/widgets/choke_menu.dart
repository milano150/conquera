import 'package:flutter/material.dart';

import '../config/chokepoints.dart';
import '../config/game_rules.dart';
import '../models/player_state.dart';
import '../models/province_state.dart';
import '../services/port_service.dart';
import '../theme/conquera_theme.dart';
import 'province_detail_dialog.dart' show GameThumb;

class ChokeMenu extends StatefulWidget {
  final String gameId;
  final String uid;
  final String gateId;
  final Map<String, String> provinceNames;
  final ValueNotifier<Map<String, ProvinceState>> provinceStates;
  final ValueNotifier<Map<String, PlayerState>> players;

  const ChokeMenu({
    super.key,
    required this.gameId,
    required this.uid,
    required this.gateId,
    required this.provinceNames,
    required this.provinceStates,
    required this.players,
  });

  @override
  State<ChokeMenu> createState() => _ChokeMenuState();
}

class _ChokeMenuState extends State<ChokeMenu> {
  final PortService _ports = PortService();
  // Slider positions while dragging, before they are saved.
  final Map<String, int> _drag = {};
  String? _error;

  Future<void> _save(ProvinceState gate,
      {bool? closed, Map<String, int>? taxes}) async {
    try {
      await _ports.setGate(
        gameId: widget.gameId,
        uid: widget.uid,
        gateId: gate.id,
        closed: closed ?? gate.gateClosed,
        taxes: taxes ?? gate.taxes,
      );
      _error = null;
    } catch (_) {
      _error = 'Something went wrong. Try again.';
    }
    if (mounted) setState(_drag.clear);
  }

  static final _radius = BorderRadius.circular(6);

  String _owner(String id, Map<String, ProvinceState> states) =>
      widget.players.value[states[id]?.ownerId]?.displayName ?? 'Unknown';

  String _place(String id) => widget.provinceNames[id] ?? id;

  Widget _card(Widget child, [Color? color]) => Container(
        padding: const EdgeInsets.all(ConqueraSpace.md),
        decoration: BoxDecoration(
          color: Colors.white.withAlpha(130),
          borderRadius: _radius,
          border: Border.all(color: ConqueraColors.divider),
        ),
        child: child,
      );

  List<Widget> _content(Map<String, ProvinceState> states) {
    final gate = states[widget.gateId];
    if (gate == null ||
        gate.ownerId != widget.uid ||
        gate.buildingType != 'chokepoint') {
      return [
        Text('This chokepoint is no longer yours.', style: ConqueraText.value)
      ];
    }
    final links = PortService.linksThrough(gate, states);
    final shut = gate.gateClosed;
    final color = shut ? ConqueraColors.danger : GameRules.gateColor;
    final action = shut ? ConqueraColors.success : ConqueraColors.danger;
    var total = 0.0;
    for (final port in links) {
      total += PortService.tollFrom(gate, port, states) * 3600;
    }
    return [
      _card(
        Row(
          children: [
            Icon(shut ? Icons.block : Icons.traffic, size: 28, color: color),
            const SizedBox(width: ConqueraSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(shut ? 'Closed' : 'Open', style: ConqueraText.name),
                  Text('${links.length} ${links.length == 1 ? 'link' : 'links'}',
                      style: ConqueraText.label),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(total.toStringAsFixed(1),
                    style: ConqueraText.figure.copyWith(color: color)),
                Text('gold / h', style: ConqueraText.label),
              ],
            ),
          ],
        ),
        color,
      ),
      for (final port in links) _link(gate, port, states),
      const SizedBox(height: ConqueraSpace.md),
      OutlinedButton.icon(
        onPressed: () => _save(gate, closed: !shut),
        icon: Icon(shut ? Icons.lock_open : Icons.block, size: 16),
        label: Text(shut ? 'Reopen' : 'Close'),
        style: OutlinedButton.styleFrom(side: BorderSide(color: action)),
      ),
      if (_error != null) ...[
        const SizedBox(height: ConqueraSpace.sm),
        Text(_error!,
            style: ConqueraText.label.copyWith(color: ConqueraColors.danger)),
      ],
    ];
  }

  Widget _link(ProvinceState gate, ProvinceState port,
      Map<String, ProvinceState> states) {
    final key = PortService.keyOf(port);
    final tax = _drag[key] ?? gate.taxes[key] ?? 0;
    final earned = PortService.tollFrom(gate, port, states) * 3600;
    return Padding(
      padding: const EdgeInsets.only(top: ConqueraSpace.sm),
      child: _card(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${_owner(port.id, states)} ⇄ '
                    '${_owner(port.portTo!, states)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ConqueraText.name,
                  ),
                ),
                Text('+${earned.toStringAsFixed(1)} / h',
                    style: ConqueraText.value
                        .copyWith(color: GameRules.gateColor)),
              ],
            ),
            Text('${_place(port.id)} – ${_place(port.portTo!)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ConqueraText.label),
            Row(
              children: [
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 8,
                      activeTrackColor: ConqueraColors.ink,
                      inactiveTrackColor:
                          ConqueraColors.divider.withAlpha(110),
                      overlayColor: ConqueraColors.ink.withAlpha(36),
                      tickMarkShape: SliderTickMarkShape.noTickMark,
                      thumbShape: GameThumb(color: ConqueraColors.ink),
                    ),
                    child: Slider(
                      value: tax.toDouble(),
                      max: GameRules.maxTaxPercent.toDouble(),
                      divisions: GameRules.maxTaxPercent ~/ 5,
                      onChanged: (v) =>
                          setState(() => _drag[key] = v.round()),
                      onChangeEnd: (v) => _save(gate,
                          taxes: {...gate.taxes, key: v.round()}),
                    ),
                  ),
                ),
                SizedBox(
                  width: 40,
                  child: Text('$tax%',
                      textAlign: TextAlign.right, style: ConqueraText.value),
                ),
              ],
            ),
          ],
        ),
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
          child: ListenableBuilder(
            listenable:
                Listenable.merge([widget.provinceStates, widget.players]),
            builder: (context, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        Chokepoint.at(widget.gateId)?.name ?? 'Chokepoint',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ConqueraText.title,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close, size: 20),
                      color: ConqueraColors.muted,
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                Divider(height: ConqueraSpace.lg, color: ConqueraColors.divider),
                ..._content(widget.provinceStates.value),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
