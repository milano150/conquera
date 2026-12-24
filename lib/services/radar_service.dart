import 'package:cloud_firestore/cloud_firestore.dart';

import '../config/game_rules.dart';
import 'server_clock.dart';

/// Turning a directional radar.
///
/// The direction is `building.dir` on the radar's province document. The
/// cooldown is kept outside the building (`dirReadyAt`, `dirReadyBy`) so
/// rebuilding doesn't skip it.
class RadarService {
  RadarService({FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _db;

  /// Aims the radar in [baseId] (see GameRules.directionNames) and starts the
  /// cooldown. Returns why it couldn't, or null once done.
  Future<String?> turn({
    required String gameId,
    required String uid,
    required String baseId,
    required int direction,
  }) {
    final ref = _db
        .collection('games')
        .doc(gameId)
        .collection('provinces')
        .doc(baseId);
    return _db.runTransaction<String?>((tx) async {
      final data = (await tx.get(ref)).data();
      final building = data?['building'];
      if (data == null ||
          data['ownerId'] != uid ||
          building is! Map ||
          building['type'] != GameRules.directionalRadar.id) {
        return 'This radar is no longer yours.';
      }
      final now = ServerClock.now();
      final ready = data['dirReadyAt'];
      if (data['dirReadyBy'] == uid &&
          ready is Timestamp &&
          now.isBefore(ready.toDate())) {
        return 'This radar is still cooling down.';
      }
      tx.update(ref, {
        'building.dir': direction,
        'dirReadyAt':
            Timestamp.fromDate(now.add(GameRules.radarTurnCooldown)),
        'dirReadyBy': uid,
      });
      return null;
    });
  }
}
