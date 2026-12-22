import 'package:flutter/material.dart';

import '../config/dev_session.dart';
import '../models/player_state.dart';
import '../screens/loading_screen.dart';
import '../services/firestore_service.dart';
import '../theme/conquera_theme.dart';
import 'fade_route.dart';
import 'light_screens_observer.dart';

/// BETA ONLY. Pick a world, then play as any player already in it.
class BetaLoginDialog extends StatefulWidget {
  const BetaLoginDialog({super.key});

  @override
  State<BetaLoginDialog> createState() => _BetaLoginDialogState();
}

class _BetaLoginDialogState extends State<BetaLoginDialog> {
  final _service = FirestoreService();
  final _world = TextEditingController();
  Map<String, PlayerState> _players = const {};
  String _gameId = '';
  String? _message;
  bool _busy = false;

  @override
  void dispose() {
    _world.dispose();
    super.dispose();
  }

  Future<void> _find() async {
    final id = _world.text.trim();
    if (id.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _message = null;
      _players = const {};
    });
    try {
      final players = await _service
          .watchPlayers(gameId: id)
          .first
          .timeout(const Duration(seconds: 15));
      if (!mounted) return;
      setState(() {
        _gameId = id;
        _players = players;
        if (players.isEmpty) _message = 'No players in that world.';
      });
    } catch (e) {
      debugPrint('Beta login failed: $e');
      if (mounted) setState(() => _message = 'Could not reach the server.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _logIn(String uid) async {
    if (_busy) return;
    setState(() => _busy = true);
    DevSession.actAs(uid);
    try {
      await _service
          .reconcileIncome(gameId: _gameId, uid: uid)
          .timeout(const Duration(seconds: 15));
    } catch (e) {
      debugPrint('Income reconcile failed: $e');
    }
    if (!mounted) return;
    final navigator = Navigator.of(context);
    navigator.pop();
    navigator.push(
      FadeRoute<void>(
        settings: const RouteSettings(name: kLightRouteName),
        builder: (_) => LoadingScreen(gameId: _gameId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: ConqueraColors.surface,
      title: Text('Log in as player', style: ConqueraText.value),
      content: SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _world,
              autocorrect: false,
              onSubmitted: (_) => _find(),
              decoration: const InputDecoration(hintText: 'enter world_id'),
            ),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(top: ConqueraSpace.sm),
                child: Text(_message!, style: ConqueraText.label),
              ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    for (final entry in _players.entries)
                      ListTile(
                        leading: CircleAvatar(
                          radius: 8,
                          backgroundColor: Color(int.tryParse(
                                'FF${entry.value.colorHex.replaceAll('#', '')}',
                                radix: 16,
                              ) ??
                              0xFF888888),
                        ),
                        title: Text(entry.value.displayName),
                        onTap: () => _logIn(entry.key),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: _busy ? null : _find,
          child: Text(_busy ? 'Loading…' : 'Find players'),
        ),
      ],
    );
  }
}
