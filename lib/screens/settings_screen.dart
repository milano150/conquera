import 'package:flutter/material.dart';

import '../config/recent_worlds.dart';
import '../config/saved_world.dart';
import '../services/firestore_service.dart';
import '../state/app_settings.dart';
import '../theme/conquera_theme.dart';
import '../widgets/fade_route.dart';
import '../widgets/light_screens_observer.dart';
import 'loading_screen.dart';

class SettingsScreen extends StatefulWidget {
  /// The world being played. The die button needs both.
  final String? gameId;
  final String? uid;

  const SettingsScreen({super.key, this.gameId, this.uid});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _dying = false;

  Future<void> _die(String gameId, String uid) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: ConqueraColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: ConqueraColors.divider),
        ),
        title: Text('Commit die?', style: ConqueraText.title),
        content: Text(
          'You lose all your territories, buildings and gold, and leave '
          "this world. This can't be undone.",
          style: ConqueraText.value,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: ConqueraColors.danger),
            ),
            child: const Text('Commit die'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;

    setState(() => _dying = true);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await FirestoreService()
          .commitDie(gameId: gameId, uid: uid)
          .timeout(const Duration(seconds: 15));
    } catch (e) {
      debugPrint('Commit die failed: $e');
      if (mounted) setState(() => _dying = false);
      messenger.showSnackBar(
          const SnackBar(content: Text('Could not reach the server.')));
      return;
    }
    await SavedWorld.clear();
    await RecentWorlds.remove(gameId);
    navigator.pushAndRemoveUntil(
      FadeRoute<void>(
        settings: const RouteSettings(name: kLightRouteName),
        builder: (_) => const LoadingScreen.toHome(),
      ),
      (route) => false,
    );
  }

  Future<void> _toggle(bool value) async {
    await AppSettings.setDarkOceans(value);
    if (mounted) setState(() {});
  }

  Future<void> _toggleSound(bool value) async {
    await AppSettings.setSoundOn(value);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: ConqueraColors.land,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            ConqueraSpace.md,
            ConqueraSpace.sm,
            ConqueraSpace.md,
            ConqueraSpace.lg,
          ),
          children: [
            // Header
            Row(
              children: [
                IconButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: Icon(Icons.arrow_back_rounded, color: ConqueraColors.ink),
                  tooltip: 'Back',
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                ConqueraSpace.sm,
                ConqueraSpace.xs,
                ConqueraSpace.sm,
                ConqueraSpace.lg,
              ),
              child: Text(
                'Settings',
                style: ConqueraText.title.copyWith(fontSize: 34),
              ),
            ),

            // Appearance
            Padding(
              padding: const EdgeInsets.fromLTRB(
                ConqueraSpace.sm,
                0,
                ConqueraSpace.sm,
                ConqueraSpace.sm,
              ),
              child: Text(
                'APPEARANCE',
                style: ConqueraText.label.copyWith(
                  letterSpacing: 1.4,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: ConqueraSpace.md,
                vertical: ConqueraSpace.sm + 4,
              ),
              decoration: BoxDecoration(
                color: ConqueraColors.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: ConqueraColors.divider),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Dark oceans', style: ConqueraText.value),
                  ),
                  _GameToggle(value: AppSettings.darkOceans, onChanged: _toggle),
                ],
              ),
            ),
            const SizedBox(height: ConqueraSpace.sm),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: ConqueraSpace.md,
                vertical: ConqueraSpace.sm + 4,
              ),
              decoration: BoxDecoration(
                color: ConqueraColors.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: ConqueraColors.divider),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Sound effects', style: ConqueraText.value),
                  ),
                  _GameToggle(value: AppSettings.soundOn, onChanged: _toggleSound),
                ],
              ),
            ),
            if ((widget.gameId, widget.uid)
                case (final gameId?, final uid?)) ...[
              const SizedBox(height: ConqueraSpace.xl),
              OutlinedButton.icon(
                onPressed: _dying ? null : () => _die(gameId, uid),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                  side: BorderSide(color: ConqueraColors.danger),
                ),
                icon: const Icon(Icons.dangerous_outlined, size: 18),
                label: const Text('Commit die'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// On/off switch in the game's button style: thin outline, 6px corners.
class _GameToggle extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;

  const _GameToggle({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    const time = Duration(milliseconds: 160);
    return Semantics(
      toggled: value,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(!value),
        child: AnimatedContainer(
          duration: time,
          width: 64,
          height: 30,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: value ? ConqueraColors.ink : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: ConqueraColors.ink),
          ),
          child: AnimatedAlign(
            duration: time,
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: value ? ConqueraColors.onInk : ConqueraColors.ink,
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(
                value ? 'ON' : 'OFF',
                style: ConqueraText.label.copyWith(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: value ? ConqueraColors.ink : ConqueraColors.onInk,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}