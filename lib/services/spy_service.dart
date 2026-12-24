import 'dart:ui' show Offset;

import 'package:cloud_firestore/cloud_firestore.dart';

import '../config/game_rules.dart';
import '../models/province_state.dart';
import 'server_clock.dart';

/// Spy networkers: sending a spy, calling it back, and getting caught.
///
/// The connection lives on the networker's province document: `building.spyTo`,
/// `spyBy`, `spyArriveAt` and `spyCaught`. The cooldown is kept outside the
/// building (`spyReadyAt`, `spyReadyBy`) so rebuilding doesn't skip it.
class SpyService {
  SpyService({FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> _provinces(String gameId) =>
      _db.collection('games').doc(gameId).collection('provinces');

  /// True if [targetId] lies inside the range of an anti espionage building of
  /// the player who owns it. [anchorOf] gives a territory's icon position and
  /// [mapWidth] the width of the (wrapping) world.
  static bool isGuarded(
    String targetId,
    Map<String, ProvinceState> states, {
    required Offset? Function(String id) anchorOf,
    required double mapWidth,
  }) {
    final owner = states[targetId]?.ownerId;
    final target = anchorOf(targetId);
    if (owner == null || target == null) return false;
    for (final s in states.values) {
      if (s.ownerId != owner) continue;
      final fraction = GameRules.guardRadiusOf(s.buildingType);
      if (fraction <= 0) continue;
      final centre = anchorOf(s.id);
      if (centre != null &&
          inCircle(target, centre, fraction * mapWidth, mapWidth)) {
        return true;
      }
    }
    return false;
  }

  /// Is [point] within [radius] of [centre] on the round world?
  static bool inCircle(
      Offset point, Offset centre, double radius, double mapWidth) {
    var dx = (point.dx - centre.dx).abs();
    if (mapWidth > 0 && dx > mapWidth / 2) dx = mapWidth - dx;
    final dy = point.dy - centre.dy;
    return dx * dx + dy * dy <= radius * radius;
  }

  /// The networker's data, or an error if it isn't a networker of [uid].
  Map<String, dynamic> _networker(
      DocumentSnapshot<Map<String, dynamic>> snap, String uid) {
    final data = snap.data();
    final building = data?['building'];
    if (data == null ||
        data['ownerId'] != uid ||
        building is! Map ||
        building['type'] != GameRules.spyNetworker.id) {
      throw const SpyException('This spy networker is no longer yours.');
    }
    return data;
  }

  /// Sends a spy from the networker in [baseId] to [targetId].
  Future<void> connect({
    required String gameId,
    required String uid,
    required String baseId,
    required String targetId,
  }) async {
    final ref = _provinces(gameId).doc(baseId);
    final targetRef = _provinces(gameId).doc(targetId);
    final error = await _db.runTransaction<String?>((tx) async {
      final snap = await tx.get(ref);
      final target = await tx.get(targetRef);
      final Map<String, dynamic> data;
      try {
        data = _networker(snap, uid);
      } on SpyException catch (e) {
        return e.message;
      }
      if (target.data()?['ownerId'] == uid) {
        return "That's your own territory.";
      }
      final building = data['building'] as Map;
      if (building['spyTo'] != null && building['spyBy'] == uid) {
        return 'Disconnect the current spy first.';
      }
      final now = ServerClock.now();
      final ready = data['spyReadyAt'];
      if (data['spyReadyBy'] == uid &&
          ready is Timestamp &&
          now.isBefore(ready.toDate())) {
        return 'This spy networker is still cooling down.';
      }
      tx.update(ref, {
        'building.spyTo': targetId,
        'building.spyBy': uid,
        'building.spyArriveAt':
            Timestamp.fromDate(now.add(GameRules.spyTravelTime)),
        'building.spyCaught': FieldValue.delete(),
      });
      return null;
    });
    if (error != null) throw SpyException(error);
  }

  /// Ends the connection and starts the cooldown. A caught spy already
  /// started it, so dismissing one doesn't start it again.
  Future<void> disconnect({
    required String gameId,
    required String uid,
    required String baseId,
  }) async {
    final ref = _provinces(gameId).doc(baseId);
    final error = await _db.runTransaction<String?>((tx) async {
      final snap = await tx.get(ref);
      final Map<String, dynamic> data;
      try {
        data = _networker(snap, uid);
      } on SpyException catch (e) {
        return e.message;
      }
      final building = data['building'] as Map;
      if (building['spyTo'] == null) return null;
      tx.update(ref, {
        'building.spyTo': FieldValue.delete(),
        'building.spyBy': FieldValue.delete(),
        'building.spyArriveAt': FieldValue.delete(),
        'building.spyCaught': FieldValue.delete(),
        if (building['spyCaught'] != true) ...{
          'spyReadyAt': Timestamp.fromDate(
              ServerClock.now().add(GameRules.spyCooldown)),
          'spyReadyBy': uid,
        },
      });
      return null;
    });
    if (error != null) throw SpyException(error);
  }

  /// Marks the spy sent to [targetId] as caught and starts the cooldown.
  Future<void> markCaught({
    required String gameId,
    required String uid,
    required String baseId,
    required String targetId,
  }) async {
    final ref = _provinces(gameId).doc(baseId);
    await _db.runTransaction<void>((tx) async {
      final snap = await tx.get(ref);
      final building = snap.data()?['building'];
      if (snap.data()?['ownerId'] != uid ||
          building is! Map ||
          building['spyTo'] != targetId ||
          building['spyBy'] != uid ||
          building['spyCaught'] == true) {
        return;
      }
      tx.update(ref, {
        'building.spyCaught': true,
        'spyReadyAt': Timestamp.fromDate(
            ServerClock.now().add(GameRules.spyCooldown)),
        'spyReadyBy': uid,
      });
    });
  }
}

class SpyException implements Exception {
  final String message;
  const SpyException(this.message);

  @override
  String toString() => message;
}
