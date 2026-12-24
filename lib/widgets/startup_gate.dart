import 'dart:io' show InternetAddress;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_version.dart';
import '../services/server_clock.dart';
import '../theme/conquera_theme.dart';

enum _Problem { offline, serverDown, outdated }

/// Holds the game back until there is internet, the server answers and (on
/// phones) the app is new enough. Shows a message box otherwise.
class StartupGate extends StatefulWidget {
  final Widget child;

  const StartupGate({super.key, required this.child});

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate> {
  bool _checking = true;
  _Problem? _problem;
  String? _updateUrl;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<_Problem?> _findProblem() async {
    const limit = Duration(seconds: 8);
    // Browsers can't do this lookup; the server check covers them.
    if (!kIsWeb) {
      try {
        await InternetAddress.lookup('google.com').timeout(limit);
      } catch (_) {
        return _Problem.offline;
      }
    }

    Map<String, dynamic>? config;
    try {
      if (FirebaseAuth.instance.currentUser == null) {
        await FirebaseAuth.instance.signInAnonymously().timeout(limit);
      }
      final snap = await FirebaseFirestore.instance
          .collection('config')
          .doc('app')
          .get(const GetOptions(source: Source.server))
          .timeout(limit);
      config = snap.data();
    } on FirebaseException catch (e) {
      // "Permission denied" still means the server answered.
      if (e.code != 'permission-denied') return _Problem.serverDown;
      debugPrint('config/app is not readable: check the Firestore rules');
    } catch (_) {
      return _Problem.serverDown;
    }

    final minBuild = config?['minBuild'];
    if (!kIsWeb && minBuild is num && kAppBuild < minBuild) {
      final url = config?['updateUrl'];
      _updateUrl = url is String ? url : null;
      return _Problem.outdated;
    }

    try {
      await ServerClock.init().timeout(limit);
    } catch (_) {
      return _Problem.serverDown;
    }
    return null;
  }

  Future<void> _check() async {
    if (!_checking) setState(() => _checking = true);
    final problem = await _findProblem();
    if (!mounted) return;
    setState(() {
      _problem = problem;
      _checking = false;
    });
  }

  Future<void> _update() async {
    final url = Uri.tryParse(_updateUrl ?? '');
    if (url != null) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_checking && _problem == null) return widget.child;

    final (icon, title, message) = switch (_problem) {
      _Problem.outdated => (
          Icons.system_update,
          'Update required',
          'You are on an old version. Update the game to keep playing.',
        ),
      _Problem.serverDown => (
          Icons.cloud_off,
          'Server offline',
          "The game server isn't responding. Try again in a little while.",
        ),
      _ => (
          Icons.wifi_off,
          'No internet',
          'Check your connection and try again.',
        ),
    };
    final outdated = _problem == _Problem.outdated;

    return Material(
      color: ConqueraColors.land,
      child: Center(
        child: _checking
            ? const CircularProgressIndicator()
            : Container(
                width: 320,
                margin: const EdgeInsets.all(ConqueraSpace.md),
                padding: const EdgeInsets.all(ConqueraSpace.lg),
                decoration: BoxDecoration(
                  color: ConqueraColors.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: ConqueraColors.divider),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 32, color: ConqueraColors.ink),
                    const SizedBox(height: ConqueraSpace.md),
                    Text(title, style: ConqueraText.title),
                    const SizedBox(height: ConqueraSpace.sm),
                    Text(message,
                        textAlign: TextAlign.center, style: ConqueraText.value),
                    const SizedBox(height: ConqueraSpace.lg),
                    OutlinedButton(
                      onPressed: outdated ? _update : _check,
                      child: Text(outdated ? 'Update' : 'Retry'),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
