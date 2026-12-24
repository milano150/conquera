import 'dart:async';

import 'package:flutter/material.dart';

import '../config/game_rules.dart';
import '../models/player_state.dart';
import '../models/province_state.dart';
import '../services/server_clock.dart';
import '../services/spy_service.dart';
import '../theme/conquera_theme.dart';

/// The window of a spy networker: pick a territory, watch the spy travel,
/// then read the territory live.
class SpyMenu extends StatefulWidget {
  final String gameId;
  final String uid;
  final String baseId;

  /// province id -> name, for every territory on the map.
  final Map<String, String> provinceNames;
  final ValueNotifier<Map<String, ProvinceState>> provinceStates;
  final ValueNotifier<Map<String, PlayerState>> players;

  /// Whether anti espionage protects a territory right now.
  final bool Function(String id) isGuarded;

  const SpyMenu({
    super.key,
    required this.gameId,
    required this.uid,
    required this.baseId,
    required this.provinceNames,
    required this.provinceStates,
    required this.players,
    required this.isGuarded,
  });

  @override
  State<SpyMenu> createState() => _SpyMenuState();
}

class _SpyMenuState extends State<SpyMenu> {
  final SpyService _spies = SpyService();
  final TextEditingController _search = TextEditingController();
  bool _busy = false;
  String? _choice;
  String? _error;

  /// Keeps the countdowns moving.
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
    _search.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      _choice = null;
    } on SpyException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = 'Something went wrong. Try again.';
    }
    if (mounted) setState(() => _busy = false);
  }

  String _place(String id) => widget.provinceNames[id] ?? id;

  String _owner(String id) {
    final owner = widget.provinceStates.value[id]?.ownerId;
    if (owner == null) return 'Unclaimed';
    return widget.players.value[owner]?.displayName ?? 'Unknown';
  }

  static String _time(Duration d) {
    final s = (d.inMilliseconds / 1000).ceil();
    if (s >= 3600) return '${s ~/ 3600}h ${(s % 3600) ~/ 60}m';
    if (s >= 60) return '${s ~/ 60}m ${s % 60}s';
    return '${s}s';
  }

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

  Widget _status(IconData icon, Color color, String title, String subtitle) =>
      _card(
        Row(
          children: [
            Icon(icon, size: 28, color: color),
            const SizedBox(width: ConqueraSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: ConqueraText.name),
                  Text(subtitle, style: ConqueraText.label),
                ],
              ),
            ),
          ],
        ),
        color,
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

  Widget _fact(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Text(label, style: ConqueraText.label),
            const SizedBox(width: ConqueraSpace.md),
            Expanded(
              child: Text(value,
                  textAlign: TextAlign.right, style: ConqueraText.value),
            ),
          ],
        ),
      );

  Widget _disconnect(String text) => _button(
        text,
        Icons.link_off,
        ConqueraColors.danger,
        () => _run(() => _spies.disconnect(
            gameId: widget.gameId, uid: widget.uid, baseId: widget.baseId)),
      );

  List<Widget> _content() {
    final base = widget.provinceStates.value[widget.baseId];
    if (base == null ||
        base.ownerId != widget.uid ||
        base.buildingType != GameRules.spyNetworker.id) {
      return [
        Text('This spy networker is no longer yours.',
            style: ConqueraText.value),
      ];
    }
    final now = ServerClock.now();
    final ready = base.spyReadyAt;
    final wait = ready != null && now.isBefore(ready)
        ? ready.difference(now)
        : null;
    final target = base.spyTo;

    if (target == null) {
      if (wait != null) {
        return [
          _status(Icons.timer_outlined, ConqueraColors.muted, 'Cooling down',
              '${_time(wait)} left'),
        ];
      }
      return _picker();
    }

    final arrive = base.spyArriveAt;
    final travelling = arrive != null && now.isBefore(arrive);
    final caught =
        base.spyCaught || (!travelling && widget.isGuarded(target));
    if (caught) {
      return [
        _status(Icons.gpp_bad, ConqueraColors.danger, 'Spy caught',
            'Anti espionage in ${_place(target)}'),
        const SizedBox(height: ConqueraSpace.md),
        _button(
          'Dismiss',
          Icons.close,
          ConqueraColors.danger,
          () => _run(() async {
            // Make sure it is recorded as caught before clearing it.
            await _spies.markCaught(
                gameId: widget.gameId,
                uid: widget.uid,
                baseId: widget.baseId,
                targetId: target);
            await _spies.disconnect(
                gameId: widget.gameId,
                uid: widget.uid,
                baseId: widget.baseId);
          }),
        ),
      ];
    }
    if (travelling) {
      return [
        _status(Icons.hourglass_empty, GameRules.spyColor, _place(target),
            'Spy arrives in ${_time(arrive!.difference(now))}'),
        const SizedBox(height: ConqueraSpace.md),
        _disconnect('Call back'),
      ];
    }

    final state = widget.provinceStates.value[target];
    return [
      _status(GameRules.spyNetworker.useIcon!, GameRules.spyColor,
          _place(target), 'Live'),
      const SizedBox(height: ConqueraSpace.sm),
      _card(Column(
        children: [
          _fact('Owner', _owner(target)),
          _fact('Power', '${(state?.troops ?? 0).floor()}'),
          _fact('Building', state?.buildingLabel ?? 'None'),
          if (state != null && state.isNavalBase)
            _fact('Navy', '${state.navy.floor()}'),
        ],
      )),
      const SizedBox(height: ConqueraSpace.md),
      _disconnect('Disconnect'),
    ];
  }

  /// Territories other players own, searchable by territory or owner. The
  /// dot is the owner's color.
  List<Widget> _picker() {
    final states = widget.provinceStates.value;
    final query = _search.text.trim().toLowerCase();
    bool isTarget(String? id) {
      final owner = states[id]?.ownerId;
      return owner != null && owner != widget.uid;
    }

    final ids = [
      for (final id in widget.provinceNames.keys)
        if (isTarget(id) &&
            (query.isEmpty ||
                _place(id).toLowerCase().contains(query) ||
                _owner(id).toLowerCase().contains(query)))
          id,
    ]..sort((a, b) => _place(a).compareTo(_place(b)));
    final choice = isTarget(_choice) ? _choice : null;

    OutlineInputBorder border(Color color) => OutlineInputBorder(
          borderRadius: _radius,
          borderSide: BorderSide(color: color),
        );

    return [
      TextField(
        controller: _search,
        onChanged: (_) => setState(() {}),
        cursorColor: ConqueraColors.ink,
        style: ConqueraText.value,
        decoration: InputDecoration(
          hintText: 'Search territory or player',
          hintStyle: ConqueraText.label,
          filled: true,
          fillColor: Colors.white.withAlpha(170),
          prefixIcon: Icon(Icons.search, color: ConqueraColors.muted),
          enabledBorder: border(ConqueraColors.divider),
          focusedBorder: border(ConqueraColors.ink),
        ),
      ),
      const SizedBox(height: ConqueraSpace.sm),
      SizedBox(
        height: 260,
        child: ListView.builder(
          itemCount: ids.length,
          itemBuilder: (context, i) {
            final id = ids[i];
            final selected = id == choice;
            return InkWell(
              borderRadius: _radius,
              onTap: () => setState(() => _choice = id),
              child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  borderRadius: _radius,
                  border: Border.all(
                    color:
                        selected ? ConqueraColors.ink : Colors.transparent,
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: widget.players.value[states[id]?.ownerId]?.color ??
                            ConqueraColors.muted,
                      ),
                    ),
                    const SizedBox(width: ConqueraSpace.sm),
                    Expanded(
                      child: Text(_place(id),
                          overflow: TextOverflow.ellipsis,
                          style: ConqueraText.value),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
      const SizedBox(height: ConqueraSpace.sm),
      _button(
        choice == null ? 'Connect' : 'Connect to ${_place(choice)}',
        Icons.link,
        GameRules.spyColor,
        choice == null
            ? null
            : () {
                FocusScope.of(context).unfocus();
                _run(() => _spies.connect(
                    gameId: widget.gameId,
                    uid: widget.uid,
                    baseId: widget.baseId,
                    targetId: choice));
              },
      ),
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
                        '${_place(widget.baseId)} spy networker',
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
                ..._content(),
                if (_error != null) ...[
                  const SizedBox(height: ConqueraSpace.sm),
                  Text(_error!,
                      style: ConqueraText.label
                          .copyWith(color: ConqueraColors.danger)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}