import 'dart:async';

import 'package:flutter/material.dart';

import '../config/chokepoints.dart';
import '../config/game_rules.dart';
import '../models/player_state.dart';
import '../models/province_state.dart';
import '../services/port_service.dart';
import '../services/server_clock.dart';
import '../theme/conquera_theme.dart';

class PortMenu extends StatefulWidget {
  final String gameId;
  final String uid;
  final String portId;
  final Map<String, String> provinceNames;
  final ValueNotifier<Map<String, ProvinceState>> provinceStates;
  final ValueNotifier<Map<String, PlayerState>> players;

  const PortMenu({
    super.key,
    required this.gameId,
    required this.uid,
    required this.portId,
    required this.provinceNames,
    required this.provinceStates,
    required this.players,
  });

  @override
  State<PortMenu> createState() => _PortMenuState();
}

class _PortMenuState extends State<PortMenu> {
  final PortService _ports = PortService();
  bool _picking = false;
  bool _busy = false;
  String? _choice;
  String? _error;
  // Keeps the cooldown countdown moving.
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

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      _picking = false;
      _choice = null;
    } catch (_) {
      _error = 'Something went wrong. Try again.';
    }
    if (mounted) setState(() => _busy = false);
  }

  String _place(ProvinceState s) => widget.provinceNames[s.id] ?? s.id;

  String _owner(ProvinceState s) =>
      widget.players.value[s.ownerId]?.displayName ?? 'Unknown';

  static final _radius = BorderRadius.circular(6);

  Widget _card(Widget child, [Color? color]) => Container(
        padding: const EdgeInsets.all(ConqueraSpace.md),
        decoration: BoxDecoration(
          color: Colors.white.withAlpha(130),
          borderRadius: _radius,
          border: Border.all(color: ConqueraColors.divider),
        ),
        child: child,
      );

  Widget _button(String text, IconData icon, Color color, VoidCallback? tap) =>
      OutlinedButton.icon(
        onPressed: _busy ? null : tap,
        icon: Icon(icon, size: 16),
        label: Text(text, overflow: TextOverflow.ellipsis),
        // Shared hollow button; only destructive actions change the outline.
        style: color == ConqueraColors.danger
            ? OutlinedButton.styleFrom(side: BorderSide(color: color))
            : null,
      );

  /// Icon, two lines of text and an optional figure on the right.
  Widget _status(IconData icon, Color color, String title, String subtitle,
          [String? figure]) =>
      _card(
        Row(
          children: [
            Icon(icon, size: 28, color: color),
            const SizedBox(width: ConqueraSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ConqueraText.name),
                  Text(subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ConqueraText.label),
                ],
              ),
            ),
            if (figure != null) ...[
              const SizedBox(width: ConqueraSpace.sm),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(figure,
                      style: ConqueraText.figure.copyWith(color: color)),
                  Text('gold / h', style: ConqueraText.label),
                ],
              ),
            ],
          ],
        ),
        color,
      );

  List<Widget> _content(Map<String, ProvinceState> states) {
    final port = states[widget.portId];
    if (port == null ||
        port.ownerId != widget.uid ||
        port.buildingType != 'port') {
      return [Text('This port is no longer yours.', style: ConqueraText.value)];
    }
    final target = states[port.portTo];
    final live = target != null &&
        target.buildingType == 'port' &&
        target.ownerId != null &&
        target.ownerId != widget.uid;
    final linked = live && PortService.connected(port, states);
    final wait = port.portReadyAt?.difference(ServerClock.now());
    final cooling = wait != null && wait > Duration.zero;
    // Linked ports and already linked players can't be picked.
    final others = [
      for (final s in states.values)
        if (s.buildingType == 'port' &&
            s.ownerId != null &&
            s.ownerId != widget.uid &&
            !PortService.isLinked(s, states) &&
            PortService.linkBetween(widget.uid, s.ownerId!, states) == null)
          s,
    ]..sort((a, b) => _place(a).compareTo(_place(b)));
    final choice = others.any((s) => s.id == _choice) ? _choice : null;

    return [
      if (linked)
        ..._linked(port, target, states)
      else if (live) ...[
        _status(Icons.hourglass_empty, GameRules.portColor, _owner(target),
            '${_place(target)} · waiting'),
        const SizedBox(height: ConqueraSpace.md),
        _button(
            'Cancel',
            Icons.close,
            ConqueraColors.danger,
            () => _run(() =>
                _ports.cancel(gameId: widget.gameId, portId: port.id))),
      ] else if (cooling)
        _status(Icons.timer_outlined, ConqueraColors.muted, 'Cooling down',
            '${wait.inMinutes}m ${wait.inSeconds % 60}s left')
      else if (!_picking) ...[
        _status(Icons.link_off, ConqueraColors.muted, 'Not linked',
            'Both sides must connect'),
        const SizedBox(height: ConqueraSpace.md),
        _button('Connect', Icons.link, GameRules.portColor,
            () => setState(() => _picking = true)),
      ] else if (others.isEmpty)
        _status(Icons.search_off, ConqueraColors.muted, 'No ports available',
            'Try again later')
      else ...[
        DropdownButtonFormField<String>(
          value: choice,
          isExpanded: true,
          borderRadius: _radius,
          dropdownColor: ConqueraColors.surface,
          hint: Text('Choose a port', style: ConqueraText.label),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.warehouse),
            filled: true,
            fillColor: Colors.white.withAlpha(170),
            border: OutlineInputBorder(borderRadius: _radius),
            enabledBorder: OutlineInputBorder(
              borderRadius: _radius,
              borderSide: BorderSide(color: ConqueraColors.divider),
            ),
          ),
          items: [
            for (final s in others)
              DropdownMenuItem(
                value: s.id,
                child: Text('${_owner(s)} · ${_place(s)}',
                    overflow: TextOverflow.ellipsis,
                    style: ConqueraText.value),
              ),
          ],
          onChanged: (v) => setState(() => _choice = v),
        ),
        const SizedBox(height: ConqueraSpace.md),
        _button(
            'Connect',
            Icons.link,
            GameRules.portColor,
            choice == null
                ? null
                : () => _run(() => _ports.connect(
                    gameId: widget.gameId,
                    uid: widget.uid,
                    portId: port.id,
                    targetId: choice))),
      ],
      if (_error != null) ...[
        const SizedBox(height: ConqueraSpace.sm),
        Text(_error!,
            style: ConqueraText.label.copyWith(color: ConqueraColors.danger)),
      ],
    ];
  }

  List<Widget> _linked(ProvinceState port, ProvinceState target,
      Map<String, ProvinceState> states) {
    final report = TradeReport.of(widget.uid, target.ownerId!, states);
    final severed = PortService.severed(port, states);
    final income = PortService.incomeOf(port, states);
    final gates = PortService.gatesOn(port, states);
    final key = PortService.keyOf(port);
    String n(double v) => v.toStringAsFixed(1);

    Widget row(Widget first, String a, String b, [TextStyle? style]) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Expanded(child: first),
              for (final v in [a, b])
                SizedBox(
                  width: 56,
                  child: Text(v,
                      textAlign: TextAlign.right,
                      style: style ?? ConqueraText.value),
                ),
            ],
          ),
        );

    Widget named(IconData? icon, String text, [Color? color]) => Row(
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: ConqueraSpace.sm),
            Flexible(
              child: Text(text,
                  overflow: TextOverflow.ellipsis, style: ConqueraText.value),
            ),
          ],
        );

    return [
      _status(
        severed ? Icons.block : Icons.handshake_outlined,
        severed ? ConqueraColors.danger : GameRules.portColor,
        _owner(target),
        severed ? '${_place(target)} · severed' : _place(target),
        income == null ? '…' : n(income * 3600),
      ),
      const SizedBox(height: ConqueraSpace.sm),
      _card(Column(children: [
        row(const SizedBox(), 'You', 'Them', ConqueraText.label),
        for (final k in {...report.mine.keys, ...report.theirs.keys})
          row(
            named(GameRules.buildingById(k)?.icon,
                GameRules.buildingById(k)?.name ?? k),
            n(report.mine[k] ?? 0),
            n(report.theirs[k] ?? 0),
          ),
        Divider(color: ConqueraColors.divider),
        row(named(Icons.swap_horiz, 'Surplus'), n(report.exports),
            n(report.imports)),
        row(named(Icons.add, 'Variety bonus'), '',
            '${(report.bonus * 100).round()}%'),
      ])),
      if (gates.isNotEmpty) ...[
        const SizedBox(height: ConqueraSpace.sm),
        _card(Column(children: [
          for (final g in gates)
            row(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  named(
                      g.gateClosed ? Icons.block : Icons.traffic,
                      Chokepoint.at(g.id)?.name ?? g.id,
                      g.gateClosed
                          ? ConqueraColors.danger
                          : GameRules.gateColor),
                  // The territory holding it, and who owns that.
                  Padding(
                    padding:
                        const EdgeInsets.only(left: 16 + ConqueraSpace.sm),
                    child: Text(
                      '${widget.provinceNames[g.id] ?? g.id} · '
                      '${g.ownerId == widget.uid ? 'You' : widget.players.value[g.ownerId]?.displayName ?? 'Unknown'}',
                      style: ConqueraText.label,
                    ),
                  ),
                ],
              ),
              '',
              g.gateClosed
                  ? 'Shut'
                  : '${g.ownerId == widget.uid ? 0 : g.taxes[key] ?? 0}%',
            ),
        ])),
      ],
      const SizedBox(height: ConqueraSpace.md),
      _button(
          'Disconnect',
          Icons.link_off,
          ConqueraColors.danger,
          () => _run(() => _ports.disconnect(
              gameId: widget.gameId,
              uid: widget.uid,
              portId: port.id,
              otherId: target.id,
              otherUid: target.ownerId!))),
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
                        '${widget.provinceNames[widget.portId] ?? widget.portId} port',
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