import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../services/account_service.dart';
import '../theme/conquera_theme.dart';

/// "Sign in with Google" on the home screen, or the signed-in email.
class AccountButton extends StatefulWidget {
  const AccountButton({super.key});

  @override
  State<AccountButton> createState() => _AccountButtonState();
}

class _AccountButtonState extends State<AccountButton> {
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    AccountService.sync().catchError(
        (Object e) => debugPrint('Account sync failed: $e'));
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on FirebaseAuthException catch (e) {
      const cancelled = [
        'popup-closed-by-user',
        'cancelled-popup-request',
        'web-context-canceled',
        'canceled',
      ];
      debugPrint('Google sign-in failed: ${e.code} ${e.message}');
      if (!cancelled.contains(e.code)) _error = 'Sign-in failed (${e.code}).';
    } catch (e) {
      debugPrint('Account action failed: $e');
      _error = 'Could not reach the server.';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = AccountService.signedIn;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () => _run(
                  signedIn ? AccountService.signOut : AccountService.signIn),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(46),
          ),
          icon: Icon(signedIn ? Icons.logout : Icons.account_circle_outlined,
              size: 18),
          label: Text(signedIn ? 'Sign out' : 'Sign in with Google'),
        ),
        if (_error != null || signedIn) ...[
          const SizedBox(height: ConqueraSpace.xs),
          Text(
            _error ?? AccountService.email ?? 'Signed in',
            textAlign: TextAlign.center,
            style: ConqueraText.label.copyWith(
                color: _error != null ? ConqueraColors.danger : null),
          ),
        ],
      ],
    );
  }
}
