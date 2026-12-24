import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/game_rules.dart';
import '../models/player_state.dart';
import '../models/province_state.dart';
import '../services/port_service.dart';
import '../theme/conquera_theme.dart';

/// The window of a global export tracker: for every resource, each player's
/// share of the world's production, as a pie chart. Looks like the province
/// (Manage) window.
class ExportMenu extends StatefulWidget {
  final String uid;
  final String baseId;
  final String baseName;

  /// Territories bordering the tracker: one must hold a port of the player.
  final Set<String> neighborIds;
  final ValueNotifier<Map<String, ProvinceState>> provinceStates;
  final ValueNotifier<Map<String, PlayerState>> players;

  const ExportMenu({
    super.key,
    required this.uid,
    required this.baseId,
    required this.baseName,
    required this.neighborIds,
    required this.provinceStates,
    required this.players,
  });

  @override
  State<ExportMenu> createState() => _ExportMenuState();
}

class _ExportMenuState extends State<ExportMenu> {
  final PageController _pages = PageController();
  int _page = 0;

  /// Every resource, in the order of the building list.
  static final List<BuildingDef> _resources = [
    for (final b in GameRules.buildings)
      if (b.goldPerSec > 0) b,
  ];

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _go(int page) => _pages.animateToPage(
        page,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );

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
        child: Padding(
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
                const SizedBox(height: ConqueraSpace.sm),
                Divider(height: 1, color: ConqueraColors.divider),
                const SizedBox(height: ConqueraSpace.md),
                ..._content(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _content() {
    final states = widget.provinceStates.value;
    Widget note(String text) => Text(text, style: ConqueraText.value);

    final base = states[widget.baseId];
    if (base == null ||
        base.ownerId != widget.uid ||
        base.buildingType != GameRules.exportTracker.id) {
      return [note('This export tracker is no longer yours.')];
    }
    final hasPort = widget.neighborIds.any((id) =>
        states[id]?.ownerId == widget.uid &&
        states[id]?.buildingType == GameRules.port.id);
    if (!hasPort) return [note('Needs a bordering port of yours.')];

    // resource id -> player id -> gold per hour.
    final byResource = <String, Map<String, double>>{};
    for (final player in widget.players.value.keys) {
      PortService.production(player, states).forEach((resource, amount) {
        (byResource[resource] ??= {})[player] = amount;
      });
    }

    final resource = _resources[_page];
    return [
      // Which resource, with buttons on both sides.
      Row(
        children: [
          _arrow(Icons.chevron_left, 'Previous',
              _page > 0 ? () => _go(_page - 1) : null),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(resource.icon, size: 18, color: ConqueraColors.muted),
                const SizedBox(width: ConqueraSpace.sm),
                Flexible(
                  child: Text(
                    resource.name,
                    overflow: TextOverflow.ellipsis,
                    style: ConqueraText.name,
                  ),
                ),
              ],
            ),
          ),
          _arrow(Icons.chevron_right, 'Next',
              _page < _resources.length - 1 ? () => _go(_page + 1) : null),
        ],
      ),
      const SizedBox(height: ConqueraSpace.md),
      // Shrinks on short screens.
      Flexible(
        child: SizedBox(
          height: 340,
          child: PageView.builder(
            controller: _pages,
            itemCount: _resources.length,
            onPageChanged: (page) => setState(() => _page = page),
            itemBuilder: (context, i) =>
                _chart(byResource[_resources[i].id] ?? const {}),
          ),
        ),
      ),
      const SizedBox(height: ConqueraSpace.sm),
      // Where you are in the list.
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < _resources.length; i++)
            Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: i == _page
                    ? ConqueraColors.ink
                    : ConqueraColors.divider,
              ),
            ),
        ],
      ),
    ];
  }

  Widget _arrow(IconData icon, String label, VoidCallback? onTap) =>
      OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(40, 36),
          padding: EdgeInsets.zero,
        ),
        child: Icon(icon, size: 20, semanticLabel: label),
      );

  /// The pie of one resource with its legend under it.
  Widget _chart(Map<String, double> amounts) {
    if (amounts.isEmpty) {
      return Center(
        child: Text('No production', style: ConqueraText.label),
      );
    }
    final total = amounts.values.fold(0.0, (a, b) => a + b);
    final entries = amounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final players = widget.players.value;
    Color colorOf(String id) => players[id]?.color ?? ConqueraColors.muted;

    return ListView(
      padding: EdgeInsets.zero,
      children: [
        Center(
          child: CustomPaint(
            size: const Size.square(160),
            painter: _PiePainter(
              slices: [
                for (final e in entries) (e.value / total, colorOf(e.key)),
              ],
              gap: ConqueraColors.surface,
            ),
          ),
        ),
        const SizedBox(height: ConqueraSpace.md),
        for (final e in entries)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colorOf(e.key),
                  ),
                ),
                const SizedBox(width: ConqueraSpace.sm),
                Expanded(
                  child: Text(
                    players[e.key]?.displayName ?? 'Unknown',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: e.key == widget.uid
                        ? ConqueraText.value
                            .copyWith(fontWeight: FontWeight.w700)
                        : ConqueraText.value,
                  ),
                ),
                const SizedBox(width: ConqueraSpace.sm),
                Text(
                  '${(e.value / total * 100).round()}%',
                  style: ConqueraText.figure.copyWith(fontSize: 16),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _PiePainter extends CustomPainter {
  /// Share (0..1) and color of each slice, clockwise from the top.
  final List<(double, Color)> slices;

  /// Color of the thin lines between slices.
  final Color gap;

  const _PiePainter({required this.slices, required this.gap});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    var start = -math.pi / 2;
    for (final (share, color) in slices) {
      final sweep = share * 2 * math.pi;
      canvas.drawArc(rect, start, sweep, true, Paint()..color = color);
      // A single slice is a plain disc.
      if (slices.length > 1) {
        canvas.drawArc(
          rect,
          start,
          sweep,
          true,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = gap,
        );
      }
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _PiePainter old) => true;
}
