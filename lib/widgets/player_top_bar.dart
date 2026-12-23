import 'dart:async';

import 'package:flutter/material.dart';

import '../models/player_state.dart';
import '../services/firestore_service.dart';
import '../services/server_clock.dart';
import '../theme/conquera_theme.dart';
import 'gold_amount.dart';
import 'player_tag.dart';

/// Top bar: menu button on the left, the player in the middle, gold on the
/// right. The two sides take equal room, so the player stays centered.
///
/// Gold is computed locally from the stored snapshot (see
/// [PlayerState.goldAt]) and refreshed once a second, so it ticks up
/// without any Firestore writes.
class PlayerTopBar extends StatefulWidget implements PreferredSizeWidget {
  final String gameId;
  final String uid;

  /// The menu (three lines) button was tapped.
  final VoidCallback onMenuPressed;

  /// The player in the middle of the bar was tapped (opens the profile).
  final VoidCallback? onProfilePressed;

  /// The gold readout on the right was tapped (opens the income screen).
  final VoidCallback? onGoldPressed;

  const PlayerTopBar({
    super.key,
    this.onProfilePressed,
    this.onGoldPressed,
    required this.gameId,
    required this.uid,
    required this.onMenuPressed,
  });

  static const double height = 56;

  /// Space kept free under the content (menu, name, gold), so the content
  /// sits a little high and the income rate doesn't touch the map.
  static const double _lift = 6;

  @override
  Size get preferredSize => const Size.fromHeight(height);

  @override
  State<PlayerTopBar> createState() => _PlayerTopBarState();
}

class _PlayerTopBarState extends State<PlayerTopBar> {
  late final Stream<PlayerState?> _stream;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _stream = FirestoreService()
        .watchPlayer(gameId: widget.gameId, uid: widget.uid);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: ConqueraColors.surface,
        border: Border(bottom: BorderSide(color: ConqueraColors.divider)),
      ),
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: PlayerTopBar.height,
          child: Padding(
            padding: const EdgeInsets.only(
              left: ConqueraSpace.md,
              right: ConqueraSpace.md,
              bottom: PlayerTopBar._lift,
            ),
            child: StreamBuilder<PlayerState?>(
              stream: _stream,
              builder: (context, snapshot) {
                final player = snapshot.data;
                return Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: IconButton(
                          onPressed: widget.onMenuPressed,
                          tooltip: 'Menu',
                          icon: const Icon(Icons.menu, size: 24),
                          color: ConqueraColors.ink,
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ),
                    InkWell(
                      onTap: widget.onProfilePressed,
                      borderRadius: BorderRadius.circular(10),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 160),
                          child: PlayerTag(
                            name: player?.displayName ?? '...',
                            color: player?.color,
                            square: true,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: InkWell(
                          onTap: widget.onGoldPressed,
                          borderRadius: BorderRadius.circular(10),
                          child: Padding(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 8),
                            child: _GoldReadout(
                              gold: player?.goldAt(ServerClock.now()),
                              rate: player?.goldRate,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Coin and current gold, level with the player name in the middle of the
/// bar, with the income rate hanging underneath.
class _GoldReadout extends StatelessWidget {
  final double? gold;
  final double? rate;

  const _GoldReadout({required this.gold, required this.rate});

  static String _thousands(double value) {
    final digits = value.floor().toString();
    final buffer = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
      buffer.write(digits[i]);
    }
    return buffer.toString();
  }

  static String _trim(double v) {
    if (v % 1 == 0) return v.toInt().toString();
    return v.toStringAsFixed(v >= 10 ? 0 : (v >= 1 ? 1 : 2));
  }

  /// Slow idle rates read better per minute (or per hour) than as 0.01/s.
  static String _rateLabel(double perSecond) {
    final sign = perSecond < 0 ? '-' : '+';
    final v = perSecond.abs();
    if (v >= 1) return '$sign${_trim(v)}/s';
    if (v * 60 >= 1) return '$sign${_trim(v * 60)}/min';
    return '$sign${_trim(v * 3600)}/hr';
  }

  @override
  Widget build(BuildContext context) {
    const area = PlayerTopBar.height - PlayerTopBar._lift;
    return SizedBox(
      height: area,
      child: Stack(
        alignment: Alignment.centerRight,
        clipBehavior: Clip.none,
        children: [
          // Centered on the bar, so it sits on the same line as the name.
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const GoldIcon(size: 18),
              const SizedBox(width: ConqueraSpace.sm),
              Text(
                gold == null ? '--' : _thousands(gold!),
                style: ConqueraText.figure,
              ),
            ],
          ),
          if (rate != null)
            Positioned(
              right: 0,
              top: area / 2 + 12,
              child: Text(
                _rateLabel(rate!),
                style: rate! < 0
                    ? ConqueraText.label.copyWith(color: ConqueraColors.danger)
                    : ConqueraText.label,
              ),
            ),
        ],
      ),
    );
  }
}