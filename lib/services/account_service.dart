import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../config/dev_session.dart';
import '../config/recent_worlds.dart';
import '../config/saved_world.dart';

/// Google sign-in. The joined-worlds list is saved in `accounts/{uid}`.
class AccountService {
  const AccountService._();

  static bool _listening = false;

  static FirebaseAuth get _auth => FirebaseAuth.instance;

  static bool get signedIn =>
      _auth.currentUser?.providerData
          .any((p) => p.providerId == 'google.com') ??
      false;

  static String? get email => _auth.currentUser?.providerData
      .where((p) => p.providerId == 'google.com')
      .firstOrNull
      ?.email;

  static DocumentReference<Map<String, dynamic>> get _doc => FirebaseFirestore
      .instance
      .collection('accounts')
      .doc(_auth.currentUser!.uid);

  /// Links Google to this device's anonymous account, so the uid (and every
  /// empire it owns) stays. If that Google account was already used before,
  /// switches to it instead.
  static Future<void> signIn() async {
    final google = GoogleAuthProvider()
      ..setCustomParameters({'prompt': 'select_account'});
    final user = _auth.currentUser!;
    var switched = false;
    try {
      if (kIsWeb) {
        await user.linkWithPopup(google);
      } else {
        await user.linkWithProvider(google);
      }
    } on FirebaseAuthException catch (e) {
      if (e.code != 'credential-already-in-use' &&
          e.code != 'email-already-in-use') {
        rethrow;
      }
      if (e.credential != null) {
        await _auth.signInWithCredential(e.credential!);
      } else if (kIsWeb) {
        await _auth.signInWithPopup(google);
      } else {
        await _auth.signInWithProvider(google);
      }
      switched = true;
    }
    await _auth.currentUser!.reload();
    DevSession.reset();
    if (switched) await SavedWorld.clear();
    // After switching, this device's old worlds belong to the old uid.
    await sync(keepLocal: !switched);
  }

  /// Loads the account's worlds onto this device and saves them back.
  static Future<void> sync({bool keepLocal = true}) async {
    if (!signedIn) return;
    final snap = await _doc.get(const GetOptions(source: Source.server));
    final remote = List<String>.from(snap.data()?['worlds'] ?? const []);
    final local = keepLocal ? await RecentWorlds.load() : const <String>[];
    await RecentWorlds.replace({...local, ...remote}.toList());
    await _save();
    // From now on every join or removal is saved to the account.
    if (!_listening) {
      _listening = true;
      RecentWorlds.changes.addListener(_save);
    }
  }

  static Future<void> _save() async {
    if (!signedIn) return;
    final doc = _doc; // fixed before any await, in case of a sign-out
    final worlds = await RecentWorlds.load();
    doc.set({'worlds': worlds}).catchError(
        (Object e) => debugPrint('Saving worlds failed: $e'));
  }

  /// Back to a fresh anonymous account with an empty list.
  static Future<void> signOut() async {
    // Fails here when offline, before anyone is signed out.
    await _doc
        .get(const GetOptions(source: Source.server))
        .timeout(const Duration(seconds: 8));
    await _auth.signOut();
    await _auth.signInAnonymously();
    DevSession.reset();
    await SavedWorld.clear();
    await RecentWorlds.replace(const []);
  }
}
