import 'package:flutter/material.dart';

import '../state/app_settings.dart';
import '../theme/conquera_theme.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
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
