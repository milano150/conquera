import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../config/game_rules.dart';
import '../config/territory_types.dart';
import '../models/battle_event.dart';
import '../models/missile_event.dart';
import '../models/log_entry.dart';
import '../models/attack_result.dart';
import '../models/player_state.dart';
import '../models/province_state.dart';
import '../models/update_entry.dart';
import 'server_clock.dart';

/// A game action that was refused for a normal reason (not enough gold,
/// not your province, ...). [message] is safe to show to the player.
class GameActionException implements Exception {
  final String message;

  const GameActionException(this.message);

  @override
  String toString() => message;
}

/// All Firestore access for Conquera lives here, so the rest of the app
/// never builds collection paths by hand.
///
/// Layout (see the DB structure we agreed on):
///   games/{gameId}
///   games/{gameId}/players/{uid}
///   games/{gameId}/provinces/{provinceId}
class FirestoreService {
  FirestoreService({FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _db;

  DocumentReference<Map<String, dynamic>> _gameRef(String gameId) =>
      _db.collection('games').doc(gameId);

  DocumentReference<Map<String, dynamic>> _playerRef(
    String gameId,
    String uid,
  ) =>
      _gameRef(gameId).collection('players').doc(uid);

  CollectionReference<Map<String, dynamic>> _provincesRef(String gameId) =>
      _gameRef(gameId).collection('provinces');

  /// Live updates of one player's document (null if it doesn't exist yet).
  Stream<PlayerState?> watchPlayer({
    required String gameId,
    required String uid,
  }) {
    return _playerRef(gameId, uid).snapshots().map(
          (snap) => snap.exists ? PlayerState.fromDoc(snap) : null,
        );
  }

  /// Live ownership/state of every province that has a document, keyed by
  /// province id. Provinces missing from the map are neutral.
  /// Refreshes the local cache of provinces and players from the server.
  Future<void> syncWorld({required String gameId}) async {
    const server = GetOptions(source: Source.server);
    await Future.wait([
      _provincesRef(gameId).get(server),
      _gameRef(gameId).collection('players').get(server),
    ]);
  }

  Stream<Map<String, ProvinceState>> watchProvinces({required String gameId}) {
    return _provincesRef(gameId).snapshots().map(
          (snap) => {
            for (final doc in snap.docs) doc.id: ProvinceState.fromDoc(doc),
          },
        );
  }

  /// Every attack that gets resolved, so all players can watch it happen.
  /// The first snapshot replays recent history; callers skip old events.
  Stream<BattleEvent> watchBattleEvents({required String gameId}) {
    return _gameRef(gameId)
        .collection('events')
        .orderBy('at', descending: true)
        .limit(5)
        .snapshots()
        .expand(
          (snap) => [
            for (final c in snap.docChanges)
              // The Log shares this collection: only attacks and abandoned
              // territories are replayed.
              if (c.type == DocumentChangeType.added &&
                  const ['attack', 'abandon']
                      .contains(c.doc.data()?['type'] ?? 'attack'))
                BattleEvent.fromDoc(c.doc),
          ],
        );
  }

  /// Every missile launch, so all players can watch it fly. The first
  /// snapshot replays recent history; callers skip old events.
  Stream<MissileEvent> watchMissileEvents({required String gameId}) {
    return _gameRef(gameId)
        .collection('missiles')
        .orderBy('at', descending: true)
        .limit(5)
        .snapshots()
        .expand(
          (snap) => [
            for (final c in snap.docChanges)
              if (c.type == DocumentChangeType.added)
                MissileEvent.fromDoc(c.doc),
          ],
        );
  }

  /// The world Log: the latest [limit] public events (annexations, attacks,
  /// joins, eliminations, respawns), oldest first, so the newest is last.
  Stream<List<LogEntry>> watchLog({
    required String gameId,
    int limit = 150,
  }) {
    return _gameRef(gameId)
        .collection('events')
        .orderBy('at', descending: true)
        .limit(limit)
        .snapshots()
        .map((snap) {
      final list = [for (final doc in snap.docs.reversed) LogEntry.fromDoc(doc)];
      // An attack and the elimination it caused share a timestamp: keep the
      // attack first. Dart's sort isn't stable, so break ties by hand.
      int rank(LogEntry e) => e.type == LogType.eliminated ? 1 : 0;
      final order = {for (var i = 0; i < list.length; i++) list[i].id: i};
      list.sort((a, b) {
        final at = a.at, bt = b.at;
        final c = at == null && bt == null
            ? 0
            : at == null
                ? 1
                : bt == null
                    ? -1
                    : at.compareTo(bt);
        if (c != 0) return c;
        final r = rank(a).compareTo(rank(b));
        return r != 0 ? r : order[a.id]!.compareTo(order[b.id]!);
      });
      return list;
    });
  }

  /// A player's personal feed (attacks they did or faced, buildings they
  /// built or destroyed): the latest [limit] entries, oldest first, so the
  /// newest is last.
  Stream<List<UpdateEntry>> watchUpdates({
    required String gameId,
    required String uid,
    int limit = 80,
  }) {
    return _playerRef(gameId, uid)
        .collection('updates')
        .orderBy('at', descending: true)
        .limit(limit)
        .snapshots()
        .map(
          (snap) => [
            for (final doc in snap.docs.reversed) UpdateEntry.fromDoc(doc),
          ],
        );
  }

  /// Live list of every player in the game, keyed by uid (for owner names
  /// and colors).
  Stream<Map<String, PlayerState>> watchPlayers({required String gameId}) {
    return _gameRef(gameId).collection('players').snapshots().map(
          (snap) => {
            for (final doc in snap.docs) doc.id: PlayerState.fromDoc(doc),
          },
        );
  }

  /// The world's attack cooldown, live. Emits null when the world doesn't
  /// set one (the caller then uses [GameRules.defaultAttackCooldown]).
  /// The admin page writes `attackCooldownMinutes` (0 = no cooldown).
  Stream<Duration?> watchAttackCooldown({required String gameId}) {
    return _gameRef(gameId).snapshots().map((snap) {
      final minutes = snap.data()?['attackCooldownMinutes'];
      if (minutes is! num || minutes < 0) return null;
      return Duration(milliseconds: (minutes * 60000).round());
    });
  }

  /// The world document's data, live (prices, cooldowns, starting time).
  /// Emits null if the world has no document.
  Stream<Map<String, dynamic>?> watchWorldDoc({required String gameId}) =>
      _gameRef(gameId).snapshots().map((snap) => snap.data());

  /// When the world starts (`startingTime` on the world document), or null
  /// if it has no start time or has already started.
  Future<DateTime?> fetchStartingTime({required String gameId}) async {
    final snap = await _gameRef(gameId).get();
    return startingTimeOf(snap.data());
  }

  /// Reads `startingTime` out of a world document's data.
  static DateTime? startingTimeOf(Map<String, dynamic>? world) {
    final t = world?['startingTime'];
    return t is Timestamp ? t.toDate() : null;
  }

  // ---------------------------------------------------------------------
  // Small readers
  // ---------------------------------------------------------------------

  int _ownedCount(DocumentSnapshot<Map<String, dynamic>> playerSnap) =>
      (playerSnap.data()?['ownedCount'] as num?)?.toInt() ?? 0;

  /// Combined gold per second of all the player's buildings.
  double _buildingIncome(DocumentSnapshot<Map<String, dynamic>> playerSnap) =>
      (playerSnap.data()?['buildingIncome'] as num?)?.toDouble() ?? 0;

  /// Gold per second the building on this province makes (0 if none). A
  /// market earns for every bordering territory its owner holds; that count
  /// is kept as 'trades' on the building and updated by [_shiftTrades]
  /// whenever a bordering province changes hands.
  double _buildingIncomeOf(
    Map<String, dynamic>? provinceData,
    String provinceId, {
    bool forInsurgent = false,
  }) {
    final building = provinceData?['building'];
    if (building is! Map) return 0;
    // A building an insurgent built in secret earns for the insurgent only,
    // never for the territory's owner.
    if (!forInsurgent && building['insurgent'] == true) return 0;
    final def = GameRules.buildingById(building['type'] as String? ?? '');
    if (def == null) return 0;
    // A port earns whatever its trade link was last worth (see PortService).
    if (def.id == 'port') {
      return (building['portIncome'] as num?)?.toDouble() ?? 0;
    }
    if (def.id == 'chokepoint') {
      return (building['chokeIncome'] as num?)?.toDouble() ?? 0;
    }
    return def.incomeFor(
      (building['trades'] as num?)?.toInt() ?? 0,
      provinceId,
    );
  }

  /// A province just changed hands from [fromOwner] (null = nobody) to
  /// [toOwner]. Markets on the bordering provinces ([neighborSnaps]) trade
  /// with one more territory if they belong to [toOwner] and one fewer if
  /// they belong to [fromOwner]. Writes the new 'trades' counts and returns
  /// how much each side's income per second changes by. Call it in the
  /// write phase of a transaction (after every read).
  ({double gain, double loss}) _shiftTrades(
    Transaction tx,
    Iterable<DocumentSnapshot<Map<String, dynamic>>> neighborSnaps, {
    required String? fromOwner,
    required String toOwner,
    String capturedBuildingType = 'none',
    bool keepsBuilding = false,
  }) {
    var gain = 0.0;
    var loss = 0.0;
    for (final snap in neighborSnaps) {
      if (!snap.exists) continue;
      final data = snap.data();
      final building = data?['building'];
      if (building is! Map) continue;
      final def = GameRules.buildingById(building['type'] as String? ?? '');
      if (def == null || !def.tradesWithNeighbors) continue;
      final owner = data?['ownerId'];
      final trades = (building['trades'] as num?)?.toInt() ?? 0;
      if (def.suppliedBy.isNotEmpty) {
        // A refinery only cares about its suppliers: the captured province
        // loses its building, so the old owner's refineries lose a supplier.
        if (fromOwner != null &&
            owner == fromOwner &&
            def.suppliedBy.contains(capturedBuildingType) &&
            trades > 0) {
          tx.update(snap.reference, {'building.trades': trades - 1});
          loss += def.incomeFor(trades, snap.id) -
              def.incomeFor(trades - 1, snap.id);
        } else if (keepsBuilding &&
            owner == toOwner &&
            def.suppliedBy.contains(capturedBuildingType)) {
          tx.update(snap.reference, {'building.trades': trades + 1});
          gain += def.incomeFor(trades + 1, snap.id) -
              def.incomeFor(trades, snap.id);
        }
        continue;
      }
      if (owner == toOwner) {
        tx.update(snap.reference, {'building.trades': trades + 1});
        gain += def.partnerRateFor(snap.id);
      } else if (fromOwner != null && owner == fromOwner && trades > 0) {
        tx.update(snap.reference, {'building.trades': trades - 1});
        loss += def.partnerRateFor(snap.id);
      }
    }
    return (gain: gain, loss: loss);
  }

  /// A supplier building (rig, oil field) of [owner] appeared (+1) or went
  /// away (-1) next to [neighborSnaps]. Updates the 'trades' of the owner's
  /// refineries there and returns the change in the owner's income per second.
  double _shiftSupply(
    Transaction tx,
    Iterable<DocumentSnapshot<Map<String, dynamic>>> neighborSnaps, {
    required String owner,
    required String supplierType,
    required int delta,
  }) {
    var change = 0.0;
    for (final snap in neighborSnaps) {
      if (!snap.exists) continue;
      final data = snap.data();
      final building = data?['building'];
      if (building is! Map || data?['ownerId'] != owner) continue;
      final def = GameRules.buildingById(building['type'] as String? ?? '');
      if (def == null || !def.suppliedBy.contains(supplierType)) continue;
      final trades = (building['trades'] as num?)?.toInt() ?? 0;
      final next = trades + delta < 0 ? 0 : trades + delta;
      if (next == trades) continue;
      tx.update(snap.reference, {'building.trades': next});
      change += def.incomeFor(next, snap.id) - def.incomeFor(trades, snap.id);
    }
    return change;
  }

  /// Bordering province ids saved on a building (markets, suppliers).
  List<String> _neighborIdsOf(Map<String, dynamic>? provinceData) {
    final building = provinceData?['building'];
    if (building is! Map) return const [];
    return (building['neighbors'] as List?)?.cast<String>() ?? const [];
  }

  /// Splits [total] power between a newly taken province and the
  /// [holders] provinces that supplied the troops, without losing any:
  /// the shares always add up to exactly [total]. Whole numbers go first and
  /// rounding favors the holders, so 5 power becomes 3 for the attacking
  /// province and 2 for the new one.
  ({double annexed, List<double> holders}) _splitPower(
    double total,
    int holders,
  ) {
    if (holders <= 0) return (annexed: total, holders: const <double>[]);
    // Not enough to go round: nobody is ever left at 0, so each province
    // gets 1 (a few power appear out of thin air in this rare case).
    if (total <= holders + 1) {
      return (annexed: 1, holders: List<double>.filled(holders, 1));
    }
    final annexed = (total / (holders + 1)).floorToDouble();
    final rest = total - annexed;
    final base = (rest / holders).floorToDouble();
    var extra = max(0.0, rest - base * holders);
    final shares = List<double>.filled(holders, base);
    for (var i = 0; i < holders && extra >= 1; i++) {
      shares[i] += 1;
      extra -= 1;
    }
    shares[0] += extra; // any fractional crumbs
    return (annexed: annexed, holders: shares);
  }

  double _troopsOf(DocumentSnapshot<Map<String, dynamic>> snap) =>
      (snap.data()?['troops'] as num?)?.toDouble() ?? 0;

  String _buildingTypeOf(Map<String, dynamic>? provinceData) {
    final building = provinceData?['building'];
    final type =
        building is Map ? (building['type'] as String? ?? 'none') : 'none';
    // Mines were removed from the game: old ones count as empty land.
    return type == 'mines' ? 'none' : type;
  }

  String _nameOf(DocumentSnapshot<Map<String, dynamic>>? snap) =>
      (snap?.data()?['displayName'] as String?) ?? 'Player';

  String _colorOf(DocumentSnapshot<Map<String, dynamic>>? snap) =>
      (snap?.data()?['colorHex'] as String?) ?? '#457B9D';

  /// Adds a line to the world Log (games/{gameId}/events) inside [tx].
  /// [data] needs actorId / actorName / actorColor, plus whatever the type
  /// uses (targetId, victimId, ...).
  void _logEvent(
    Transaction tx,
    String gameId,
    String type,
    Map<String, dynamic> data,
  ) {
    tx.set(_gameRef(gameId).collection('events').doc(), {
      'type': type,
      ...data,
      'at': FieldValue.serverTimestamp(),
    });
  }

  /// Ids of [ownerId]'s territories that hold a treasury or a vault. Queried
  /// before a transaction (which can't run queries) and re-read inside it.
  Future<List<String>> _storageIds(String gameId, String? ownerId) async {
    if (ownerId == null) return const [];
    final docs =
        await _provincesRef(gameId).where('ownerId', isEqualTo: ownerId).get();
    return [
      for (final doc in docs.docs)
        if (_buildingTypeOf(doc.data()) == GameRules.treasury.id ||
            _buildingTypeOf(doc.data()) == GameRules.vault.id)
          doc.id,
    ];
  }

  /// Gold that moves to the attacker when [target] is annexed from the player
  /// in [victimSnap]. [storage] are the re-read [_storageIds] documents.
  double _lootOf({
    required DocumentSnapshot<Map<String, dynamic>>? victimSnap,
    required DocumentSnapshot<Map<String, dynamic>> target,
    required Iterable<DocumentSnapshot<Map<String, dynamic>>> storage,
    required DateTime now,
  }) {
    if (victimSnap == null || !victimSnap.exists) return 0;
    final types = <String, String>{
      for (final snap in [...storage, target])
        if (snap.exists && snap.data()?['ownerId'] == victimSnap.id)
          snap.id: _buildingTypeOf(snap.data()),
    };
    return GameRules.lootFor(
      gold: PlayerState.fromDoc(victimSnap).goldAt(now),
      territories: _ownedCount(victimSnap),
      buildingType: _buildingTypeOf(target.data()),
      vaults: types.values.where((t) => t == GameRules.vault.id).length,
      treasuries: types.values.where((t) => t == GameRules.treasury.id).length,
    );
  }

  /// The building on an annexed province as its new owner [uid] gets it, and
  /// what it earns them. A market or refinery recounts its partners among the
  /// bordering provinces. A building an insurgent hid there is lost.
  ({Map<String, dynamic> building, double income}) _handOver(
    Map<String, dynamic>? provinceData,
    String provinceId,
    Iterable<DocumentSnapshot<Map<String, dynamic>>> neighborSnaps,
    String uid,
  ) {
    final old = provinceData?['building'];
    final def = GameRules.buildingById(_buildingTypeOf(provinceData));
    if (old is! Map || old['insurgent'] == true || def == null) {
      return (building: {'type': 'none', 'level': 0}, income: 0);
    }
    final building = Map<String, dynamic>.from(old);
    var trades = 0;
    if (def.tradesWithNeighbors) {
      trades = neighborSnaps
          .where((snap) =>
              snap.exists &&
              snap.data()?['ownerId'] == uid &&
              def.countsAsPartner(_buildingTypeOf(snap.data())))
          .length;
      building['trades'] = trades;
    }
    return (building: building, income: def.incomeFor(trades, provinceId));
  }

  /// The fields to write when a player's income changes: gold is settled
  /// up to [now] at the OLD rate (minus any [spend]), then the new counts
  /// and the rate derived from them are stored. Without settling, changing
  /// the rate would retroactively change gold already earned.
  Map<String, dynamic> _settledIncomeUpdate(
    DocumentSnapshot<Map<String, dynamic>> playerSnap, {
    required int owned,
    required double buildingIncome,
    required DateTime now,
    double spend = 0,
  }) {
    final territories = owned < 0 ? 0 : owned;
    // Repeated adding and subtracting can leave tiny float leftovers.
    final income = buildingIncome < 1e-9 ? 0.0 : buildingIncome;
    return {
      'gold': PlayerState.fromDoc(playerSnap).goldAt(now) - spend,
      'goldUpdatedAt': FieldValue.serverTimestamp(),
      'ownedCount': territories,
      'buildingIncome': income,
      'goldRate': GameRules.incomeRate(
        territories: territories,
        buildingIncome: income,
      ),
    };
  }

  // ---------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------

  /// DEBUG ONLY: makes [uid] the owner of [provinceId], no questions asked.
  /// Real claiming will go through a Cloud Function that checks gold,
  /// adjacency, and so on.
  ///
  /// Ownership changes the income rate (territories, the building on the
  /// province, and markets next door), so each affected player's gold is
  /// settled first and only then given the new rate. All of it happens in
  /// one transaction. Like in an invasion, the building on the province is
  /// lost. [neighborIds] are the bordering provinces, so neighboring markets
  /// can update who they trade with.
  Future<void> claimProvince({
    required String gameId,
    required String provinceId,
    required String uid,
    Iterable<String> neighborIds = const [],
  }) async {
    final provinceRef = _provincesRef(gameId).doc(provinceId);
    final newOwnerRef = _playerRef(gameId, uid);
    final neighborRefs = [
      for (final id in neighborIds.toSet())
        if (id != provinceId) _provincesRef(gameId).doc(id),
    ];

    await _db.runTransaction((tx) async {
      // Firestore transactions require every read before any write.
      final provinceSnap = await tx.get(provinceRef);
      final provinceData = provinceSnap.data();
      final previousOwnerId = provinceData?['ownerId'] as String?;
      if (previousOwnerId == uid) return; // already yours

      final incomeDelta = _buildingIncomeOf(provinceData, provinceId);

      final newOwnerSnap = await tx.get(newOwnerRef);
      DocumentReference<Map<String, dynamic>>? previousOwnerRef;
      DocumentSnapshot<Map<String, dynamic>>? previousOwnerSnap;
      if (previousOwnerId != null) {
        previousOwnerRef = _playerRef(gameId, previousOwnerId);
        previousOwnerSnap = await tx.get(previousOwnerRef);
      }
      final neighborSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in neighborRefs) {
        neighborSnaps.add(await tx.get(ref));
      }

      final now = ServerClock.now();
      final shift = _shiftTrades(
        tx,
        neighborSnaps,
        fromOwner: previousOwnerId,
        toOwner: uid,
        capturedBuildingType: _buildingTypeOf(provinceData),
      );

      if (provinceSnap.exists) {
        tx.update(provinceRef, {
          'ownerId': uid,
          'building': {'type': 'none', 'level': 0},
        });
      } else {
        tx.set(provinceRef, {
          'ownerId': uid,
          'troops': 1,
          'troopsUpdatedAt': FieldValue.serverTimestamp(),
          'building': {'type': 'none', 'level': 0},
        });
      }

      if (newOwnerSnap.exists) {
        tx.update(
          newOwnerRef,
          _settledIncomeUpdate(
            newOwnerSnap,
            owned: _ownedCount(newOwnerSnap) + 1,
            buildingIncome: _buildingIncome(newOwnerSnap) + shift.gain,
            now: now,
          ),
        );
      }

      if (previousOwnerRef != null &&
          previousOwnerSnap != null &&
          previousOwnerSnap.exists) {
        tx.update(
          previousOwnerRef,
          _settledIncomeUpdate(
            previousOwnerSnap,
            owned: _ownedCount(previousOwnerSnap) - 1,
            buildingIncome:
                _buildingIncome(previousOwnerSnap) - incomeDelta - shift.loss,
            now: now,
          ),
        );
      }
    });
  }

  /// Builds [building] on a province the player owns: pays the price,
  /// puts the building on the province, and raises the player's income if
  /// it makes gold. [neighborIds] are the bordering provinces: a market
  /// starts out trading with the ones the player owns. Throws
  /// [GameActionException] if it isn't allowed,
  /// including when the building doesn't fit the territory (a harbor on a
  /// landlocked country, a rig off an island archipelago).
  ///
  /// NOTE: like [claimProvince], this runs on the client for now. It
  /// should move into a Cloud Function before real players use it.
  Future<void> constructBuilding({
    required String gameId,
    required String provinceId,
    required String uid,
    required BuildingDef building,
    required Iterable<String> neighborIds,
  }) async {
    final provinceRef = _provincesRef(gameId).doc(provinceId);
    final playerRef = _playerRef(gameId, uid);
    final neighbors = neighborIds.toSet()..remove(provinceId);
    // Each building of the same kind the player already owns makes the next
    // one pricier. (Transactions can't run queries, so count them first.)
    final owned = await _provincesRef(gameId)
        .where('ownerId', isEqualTo: uid)
        .get();
    final sameKind = owned.docs
        .where((d) => _buildingTypeOf(d.data()) == building.id)
        .length;
    final price = GameRules.buildCostFor(building, sameKind);
    // Only a market needs to know who the neighbors belong to.
    final supplies = GameRules.suppliesOthers(building.id);
    final needsNeighbor = building.requiresNeighbor.isNotEmpty;
    final neighborRefs = [
      if (building.tradesWithNeighbors || supplies || needsNeighbor)
        for (final id in neighbors) _provincesRef(gameId).doc(id),
    ];

    final error = await _db.runTransaction<String?>((tx) async {
      final provinceSnap = await tx.get(provinceRef);
      final playerSnap = await tx.get(playerRef);
      final neighborSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in neighborRefs) {
        neighborSnaps.add(await tx.get(ref));
      }

      final data = provinceSnap.data();
      if (!provinceSnap.exists || data?['ownerId'] != uid) {
        return "You don't own this province.";
      }
      if (!playerSnap.exists) return 'Player not found.';
      if (_buildingTypeOf(data) != 'none') {
        return 'This province already has a building.';
      }
      if (!GameRules.canBuildHere(
        building,
        provinceId,
        neighbors: neighbors.length,
      )) {
        return "You can't build a ${building.name} in this territory.";
      }

      final now = ServerClock.now();
      final buildReadyAt = PlayerState.fromDoc(playerSnap).buildReadyAt;
      if (buildReadyAt != null && now.isBefore(buildReadyAt)) {
        final secs = (buildReadyAt.difference(now).inMilliseconds / 1000).ceil();
        return 'You can build again in $secs s.';
      }
      final gold = PlayerState.fromDoc(playerSnap).goldAt(now);
      if (gold < price) return 'Not enough gold.';

      // A market trades with the bordering territories the player owns.
      // (a refinery only counts bordering suppliers of the player).
      final trades = neighborSnaps
          .where((snap) =>
              snap.exists &&
              snap.data()?['ownerId'] == uid &&
              building.countsAsPartner(_buildingTypeOf(snap.data())))
          .length;
      if (needsNeighbor &&
          !neighborSnaps.any((snap) =>
              snap.exists &&
              snap.data()?['ownerId'] == uid &&
              building.requiresNeighbor
                  .contains(_buildingTypeOf(snap.data())))) {
        final needed = building.requiresNeighbor
            .map((id) => GameRules.buildingById(id)?.name.toLowerCase() ?? id)
            .join(' or ');
        return 'A ${building.name} needs a bordering $needed of yours.';
      }
      if (building.suppliedBy.isNotEmpty && trades == 0) {
        return 'A ${building.name} needs a bordering rig or oil field of yours.';
      }
      var addedIncome = building.incomeFor(trades, provinceId);
      // A new rig or oil field switches on the player's bordering refineries.
      if (supplies) {
        addedIncome += _shiftSupply(
          tx,
          neighborSnaps,
          owner: uid,
          supplierType: building.id,
          delta: 1,
        );
      }

      tx.update(provinceRef, {
        // A new naval base starts with no navy.
        if (building.navalRadius > 0) 'navy': 0,
        if (building.navalRadius > 0) 'fleet': FieldValue.delete(),
        'building': {
          'type': building.id,
          'level': 1,
          if (building.tradesWithNeighbors || supplies)
            'neighbors': neighbors.toList(),
          if (building.tradesWithNeighbors) 'trades': trades,
        },
      });
      tx.update(
        playerRef,
        _settledIncomeUpdate(
          playerSnap,
          owned: _ownedCount(playerSnap),
          buildingIncome: _buildingIncome(playerSnap) + addedIncome,
          now: now,
          spend: price.toDouble(),
        ),
      );
      tx.set(playerRef.collection('updates').doc(), {
        'type': 'build',
        'provinceId': provinceId,
        'buildingId': building.id,
        'at': FieldValue.serverTimestamp(),
      });
      return null;
    });

    if (error != null) throw GameActionException(error);
  }

  /// Removes the building from a province the player owns. No refund. If it
  /// made gold, the player's income drops accordingly (gold earned so
  /// far is settled first). Throws [GameActionException] if not allowed.
  Future<void> destroyBuilding({
    required String gameId,
    required String provinceId,
    required String uid,
  }) async {
    final provinceRef = _provincesRef(gameId).doc(provinceId);
    final playerRef = _playerRef(gameId, uid);

    final error = await _db.runTransaction<String?>((tx) async {
      final provinceSnap = await tx.get(provinceRef);
      final playerSnap = await tx.get(playerRef);

      final data = provinceSnap.data();
      if (!provinceSnap.exists || data?['ownerId'] != uid) {
        return "You don't own this province.";
      }
      if (!playerSnap.exists) return 'Player not found.';
      if (_buildingTypeOf(data) == 'none') {
        return 'There is nothing to destroy here.';
      }

      final removedIncome = _buildingIncomeOf(data, provinceId);

      // A rig or oil field also switches off the refineries next to it.
      final destroyedType = _buildingTypeOf(data);
      final neighborSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      if (GameRules.suppliesOthers(destroyedType)) {
        for (final id in _neighborIdsOf(data)) {
          neighborSnaps.add(await tx.get(_provincesRef(gameId).doc(id)));
        }
      }
      final supplyChange = _shiftSupply(
        tx,
        neighborSnaps,
        owner: uid,
        supplierType: destroyedType,
        delta: -1,
      );

      final now = ServerClock.now();
      final old = data?['building'];
      tx.update(provinceRef, {
        'building': {'type': 'none', 'level': 0},
        // Destroying a spy networker with a spy out is no way around the
        // cooldown.
        if (old is Map &&
            old['spyTo'] != null &&
            old['spyCaught'] != true) ...{
          'spyReadyAt': Timestamp.fromDate(now.add(GameRules.spyCooldown)),
          'spyReadyBy': uid,
        },
      });
      tx.update(playerRef, {
        ..._settledIncomeUpdate(
          playerSnap,
          owned: _ownedCount(playerSnap),
          buildingIncome:
              _buildingIncome(playerSnap) - removedIncome + supplyChange,
          now: now,
        ),
        // Starts the "can't build yet" cooldown.
        'lastDestroyAt': Timestamp.fromDate(now),
      });
      tx.set(playerRef.collection('updates').doc(), {
        'type': 'destroy',
        'provinceId': provinceId,
        'buildingId': _buildingTypeOf(data),
        'at': FieldValue.serverTimestamp(),
      });
      return null;
    });

    if (error != null) throw GameActionException(error);
  }

  /// Fires the missile silo in [siloId] at the enemy province [targetId]
  /// (the caller checks the range). Costs [GameRules.missileCost], and the
  /// silo then reloads for [GameRules.missileCooldown]. A hit destroys the
  /// building in the target and removes [GameRules.missilePowerDamage] power
  /// (the garrison of 1 stays). Both players get an Update; there is no Log
  /// entry. Throws [GameActionException] if it isn't allowed.
  Future<void> fireMissile({
    required String gameId,
    required String uid,
    required String siloId,
    required String targetId,
    Iterable<String> siloNeighborIds = const [],
  }) async {
    final siloRef = _provincesRef(gameId).doc(siloId);
    final targetRef = _provincesRef(gameId).doc(targetId);
    final attackerRef = _playerRef(gameId, uid);
    final siloNeighborRefs = [
      for (final id in siloNeighborIds.toSet()..remove(siloId))
        _provincesRef(gameId).doc(id),
    ];

    final error = await _db.runTransaction<String?>((tx) async {
      final siloSnap = await tx.get(siloRef);
      final targetSnap = await tx.get(targetRef);
      final attackerSnap = await tx.get(attackerRef);
      final siloNeighborSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in siloNeighborRefs) {
        siloNeighborSnaps.add(await tx.get(ref));
      }

      final silo = siloSnap.data();
      final target = targetSnap.data();
      if (!siloSnap.exists ||
          silo?['ownerId'] != uid ||
          _buildingTypeOf(silo) != GameRules.missileSilo.id) {
        return 'You need a missile silo here.';
      }
      final victimId = target?['ownerId'];
      if (!targetSnap.exists || victimId is! String) {
        return 'There is nothing to hit there.';
      }
      if (victimId == uid) return "You can't fire at your own territory.";
      if (!attackerSnap.exists) return 'Player not found.';
      final victimRef = _playerRef(gameId, victimId);
      final victimSnap = await tx.get(victimRef);
      // Destroying a rig or oil field also switches off the victim's
      // refineries next to it.
      final hitSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      if (GameRules.suppliesOthers(_buildingTypeOf(target))) {
        for (final id in _neighborIdsOf(target)) {
          hitSnaps.add(await tx.get(_provincesRef(gameId).doc(id)));
        }
      }

      // A dome on the target, or on a bordering territory of its owner,
      // swallows the missile.
      var shielded = GameRules.missileShield(_buildingTypeOf(target));
      for (final id in _neighborIdsOf(target)) {
        final n = await tx.get(_provincesRef(gameId).doc(id));
        final nd = n.data();
        if (n.exists &&
            nd?['ownerId'] == victimId &&
            GameRules.missileShield(_buildingTypeOf(nd))) {
          shielded = true;
        }
      }

      // A bordering missile arsenal of the owner makes the missile cheaper.
      final missilePrice = GameRules.missileCostWith(GameRules.arsenalCount([
        for (final snap in siloNeighborSnaps)
          if (snap.exists && snap.data()?['ownerId'] == uid)
            _buildingTypeOf(snap.data()),
      ]));
      final now = ServerClock.now();
      final siloBuilding = silo?['building'];
      final lastUsed = siloBuilding is Map ? siloBuilding['lastUsedAt'] : null;
      if (lastUsed is Timestamp) {
        final readyAt = lastUsed.toDate().add(GameRules.missileCooldown);
        if (now.isBefore(readyAt)) {
          final mins = (readyAt.difference(now).inSeconds / 60).ceil();
          return 'This silo reloads in $mins min.';
        }
      }
      final gold = PlayerState.fromDoc(attackerSnap).goldAt(now);
      if (gold < missilePrice) return 'Not enough gold.';

      final hitBuilding = _buildingTypeOf(target);
      // Walls and fortresses withstand missiles; only the power is lost.
      final survives = GameRules.defenseMultiplier(hitBuilding) > 1;
      final destroyed = survives ? 'none' : hitBuilding;
      if (shielded) {
        // The missile is spent and intercepted: gold and reload time are
        // paid, the target is untouched.
        tx.update(siloRef, {'building.lastUsedAt': Timestamp.fromDate(now)});
        tx.update(
          attackerRef,
          _settledIncomeUpdate(
            attackerSnap,
            owned: _ownedCount(attackerSnap),
            buildingIncome: _buildingIncome(attackerSnap),
            now: now,
            spend: missilePrice.toDouble(),
          ),
        );
        final blocked = {
          'type': 'missile',
          'attackerId': uid,
          'defenderId': victimId,
          'targetId': targetId,
          'provinceId': siloId,
          'targetBuilding': hitBuilding,
          'powerRemoved': 0,
          'intercepted': true,
          'at': FieldValue.serverTimestamp(),
        };
        tx.set(attackerRef.collection('updates').doc(), blocked);
        tx.set(victimRef.collection('updates').doc(), blocked);
        // Every map shows an "intercepted by dome" pop-up on the target
        // (no error, so no snackbar).
        tx.set(_gameRef(gameId).collection('missiles').doc(), {
          'attackerId': uid,
          'defenderId': victimId,
          'fromId': siloId,
          'targetId': targetId,
          'building': hitBuilding,
          'intercepted': true,
          'at': FieldValue.serverTimestamp(),
        });
        return null;
      }
      final troops = (target?['troops'] as num?)?.toDouble() ?? 0;
      final reduced = troops - GameRules.missilePowerDamage;
      final left = troops <= 1 ? troops : (reduced < 1 ? 1.0 : reduced);
      final removedIncome = _buildingIncomeOf(target, targetId) -
          _shiftSupply(
            tx,
            hitSnaps,
            owner: victimId,
            supplierType: hitBuilding,
            delta: -1,
          );

      tx.update(siloRef, {'building.lastUsedAt': Timestamp.fromDate(now)});
      tx.update(targetRef, {
        'troops': left,
        'troopsUpdatedAt': FieldValue.serverTimestamp(),
        if (!survives) 'building': {'type': 'none', 'level': 0},
      });
      tx.update(
        attackerRef,
        _settledIncomeUpdate(
          attackerSnap,
          owned: _ownedCount(attackerSnap),
          buildingIncome: _buildingIncome(attackerSnap),
          now: now,
          spend: missilePrice.toDouble(),
        ),
      );
      if (victimSnap.exists && removedIncome != 0) {
        tx.update(
          victimRef,
          _settledIncomeUpdate(
            victimSnap,
            owned: _ownedCount(victimSnap),
            buildingIncome: _buildingIncome(victimSnap) - removedIncome,
            now: now,
          ),
        );
      }

      // Both players get the same Update. Nothing goes into the Log.
      final report = {
        'type': 'missile',
        'attackerId': uid,
        'defenderId': victimId,
        'targetId': targetId,
        'provinceId': siloId,
        'targetBuilding': destroyed,
        'powerRemoved': troops - left,
        'at': FieldValue.serverTimestamp(),
      };
      tx.set(attackerRef.collection('updates').doc(), report);
      tx.set(victimRef.collection('updates').doc(), report);

      // For the flight animation on everybody's map.
      tx.set(_gameRef(gameId).collection('missiles').doc(), {
        'attackerId': uid,
        'defenderId': victimId,
        'fromId': siloId,
        'targetId': targetId,
        'building': destroyed,
        'at': FieldValue.serverTimestamp(),
      });
      return null;
    });

    if (error != null) throw GameActionException(error);
  }

  /// Buys [unit] for a province the player owns and adds its power to the
  /// province's troops. Income doesn't change, so only gold is settled.
  /// Throws [GameActionException] if it isn't allowed.
  Future<void> recruitTroops({
    required String gameId,
    required String provinceId,
    required String uid,
    required UnitDef unit,
  }) async {
    final provinceRef = _provincesRef(gameId).doc(provinceId);
    final playerRef = _playerRef(gameId, uid);

    final error = await _db.runTransaction<String?>((tx) async {
      final provinceSnap = await tx.get(provinceRef);
      final playerSnap = await tx.get(playerRef);

      final data = provinceSnap.data();
      if (!provinceSnap.exists || data?['ownerId'] != uid) {
        return "You don't own this province.";
      }
      if (!playerSnap.exists) return 'Player not found.';

      final now = ServerClock.now();
      final gold = PlayerState.fromDoc(playerSnap).goldAt(now);
      if (gold < unit.cost) return 'Not enough gold.';

      final troops = (data?['troops'] as num?)?.toDouble() ?? 0;

      tx.update(provinceRef, {
        'troops': troops + unit.power,
        'troopsUpdatedAt': FieldValue.serverTimestamp(),
      });
      tx.update(playerRef, {
        'gold': gold - unit.cost,
        'goldUpdatedAt': FieldValue.serverTimestamp(),
      });
      return null;
    });

    if (error != null) throw GameActionException(error);
  }

  /// Buys [unit] of navy for the naval base in [provinceId]. A base holds at
  /// most [GameRules.maxNavy]. Throws [GameActionException] if not allowed.
  Future<void> recruitNavy({
    required String gameId,
    required String provinceId,
    required String uid,
    required UnitDef unit,
    Iterable<String> neighborIds = const [],
  }) async {
    final provinceRef = _provincesRef(gameId).doc(provinceId);
    final playerRef = _playerRef(gameId, uid);
    final neighborRefs = [
      for (final id in neighborIds.toSet()..remove(provinceId))
        _provincesRef(gameId).doc(id),
    ];

    final error = await _db.runTransaction<String?>((tx) async {
      final provinceSnap = await tx.get(provinceRef);
      final playerSnap = await tx.get(playerRef);
      final neighborSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in neighborRefs) {
        neighborSnaps.add(await tx.get(ref));
      }

      final data = provinceSnap.data();
      if (!provinceSnap.exists || data?['ownerId'] != uid) {
        return "You don't own this province.";
      }
      if (!playerSnap.exists) return 'Player not found.';
      if (GameRules.navalRadiusOf(_buildingTypeOf(data)) <= 0) {
        return 'You need a naval base here.';
      }

      if (ProvinceState.fromDoc(provinceSnap).awayFleet(ServerClock.now()) !=
          null) {
        return 'Your fleet is away. Add navy once it is back.';
      }

      final navy = (data?['navy'] as num?)?.toDouble() ?? 0;
      // Bordering shipyards of the owner raise the capacity (max 2 count).
      final capacity = GameRules.maxNavyFor(GameRules.shipyardCount([
        for (final snap in neighborSnaps)
          if (snap.exists && snap.data()?['ownerId'] == uid)
            _buildingTypeOf(snap.data()),
      ]));
      if (navy >= capacity) {
        return 'A naval base holds at most ${capacity.floor()} navy.';
      }
      final now = ServerClock.now();
      final gold = PlayerState.fromDoc(playerSnap).goldAt(now);
      if (gold < unit.cost) return 'Not enough gold.';

      // Navy can be fractional (battle leftovers), so the last point tops
      // the base up to exactly the limit instead of being refused.
      final newNavy = (navy + unit.power).clamp(0, capacity).toDouble();
      tx.update(provinceRef, {'navy': newNavy});
      tx.update(playerRef, {
        'gold': gold - unit.cost,
        'goldUpdatedAt': FieldValue.serverTimestamp(),
      });
      return null;
    });

    if (error != null) throw GameActionException(error);
  }

  /// Sends the fleet of the base in [baseId] toward [targetId]; it arrives
  /// after [travel] (the caller checks the range). Nothing is attacked.
  Future<void> sendFleet({
    required String gameId,
    required String uid,
    required String baseId,
    required String targetId,
    required Duration travel,
  }) async {
    final baseRef = _provincesRef(gameId).doc(baseId);
    final targetRef = _provincesRef(gameId).doc(targetId);

    final error = await _db.runTransaction<String?>((tx) async {
      final baseSnap = await tx.get(baseRef);
      final targetSnap = await tx.get(targetRef);
      final base = ProvinceState.fromDoc(baseSnap);
      if (base.ownerId != uid || !base.isNavalBase) {
        return 'You need a naval base here.';
      }
      final now = ServerClock.now();
      if (base.awayFleet(now) != null) return 'Your fleet is already away.';
      if (!GameRules.canAct(base.navy)) return 'Your navy is too weak.';
      if (!TerritoryTypes.isCoastal(targetId)) {
        return 'A navy can only reach coastal territories.';
      }
      if (targetSnap.data()?['ownerId'] == uid) {
        return 'Pick an enemy or unclaimed territory.';
      }
      tx.update(baseRef, {
        'fleet': {
          'owner': uid,
          'targetId': targetId,
          'departAt': Timestamp.fromDate(now),
          'arriveAt': Timestamp.fromDate(now.add(travel)),
        },
      });
      return null;
    });

    if (error != null) throw GameActionException(error);
  }

  /// Calls the fleet of [baseId] home. The trip back takes as long as the
  /// trip out.
  Future<void> abortFleet({
    required String gameId,
    required String uid,
    required String baseId,
  }) async {
    final baseRef = _provincesRef(gameId).doc(baseId);
    final error = await _db.runTransaction<String?>((tx) async {
      final base = ProvinceState.fromDoc(await tx.get(baseRef));
      final now = ServerClock.now();
      final fleet = base.awayFleet(now);
      if (base.ownerId != uid || fleet == null) return 'No fleet to call back.';
      if (fleet.isReturning()) return 'Your fleet is already on its way back.';
      // Turning round early: the way back takes as long as the way out so far.
      final out = now.difference(fleet.departAt);
      final back = out < fleet.travelTime ? out : fleet.travelTime;
      tx.update(baseRef, {
        'fleet.returnAt': Timestamp.fromDate(now.add(back)),
      });
      return null;
    });
    if (error != null) throw GameActionException(error);
  }

  /// [uid] attacks [targetId].
  ///
  /// Who fights: every province [uid] owns among [neighborIds] (the target's
  /// bordering provinces), plus every barracks province [uid] owns that
  /// borders one of those. A province with only 1 power ([GameRules.canAct])
  /// never fights: it is left untouched, though it still counts as a
  /// bordering province that a barracks can link to. [supportLinks] maps each candidate barracks
  /// province to the provinces it borders (worked out from the map geometry
  /// by the caller); the transaction re-checks ownership and the building.
  ///
  /// Attacker power X = the troops of everyone fighting added together;
  /// defender power Y = the target's troops (times 1.5 if it has a fortress)
  /// plus the troops of the defender's barracks that border the target.
  /// No luck: if X > Y the attacker wins, otherwise (a tie included) the
  /// defender holds.
  ///
  /// Win: the leftover X - Y is normalized: split equally between every
  /// province that fought and the annexed province (which changes hands),
  /// except barracks, which only supplied troops and end up empty. The
  /// building on the annexed province and the gold stored there
  /// ([GameRules.lootFor]) pass to the attacker.
  /// The defending barracks lose all their troops. Loss: everyone who fought
  /// loses [GameRules.failedAttackLossShare] of their troops, and the
  /// defence loses the same total amount, spread over the target and its
  /// barracks in proportion to their troops.
  /// Either way the attacker's cooldown starts.
  ///
  /// Throws [GameActionException] if the attack isn't allowed.
  ///
  /// NOTE: runs on the client for now, like the other actions. Move it into
  /// a Cloud Function (with its own border check) before real players.
  Future<AttackResult> attackProvince({
    required String gameId,
    required String uid,
    required String targetId,
    required Iterable<String> neighborIds,
    Map<String, Set<String>> supportLinks = const {},
    Set<String> fleetBaseIds = const {},
  }) async {
    final targetRef = _provincesRef(gameId).doc(targetId);
    final attackerRef = _playerRef(gameId, uid);
    final borderIds = neighborIds.toSet()..remove(targetId);
    final borderRefs = [
      for (final id in borderIds) _provincesRef(gameId).doc(id),
    ];
    final supportIds = [
      for (final id in supportLinks.keys)
        if (id != targetId && !borderIds.contains(id)) id,
    ];
    final supportRefs = [
      for (final id in supportIds) _provincesRef(gameId).doc(id),
    ];

    final fleetRefs = [
      for (final id in fleetBaseIds) _provincesRef(gameId).doc(id),
    ];

    final victimId =
        (await targetRef.get()).data()?['ownerId'] as String?;
    final storageIds = await _storageIds(gameId, victimId);

    AttackResult? result;
    String? error;
    // Territories involved, with troops before and after (for the Updates
    // feed of both players).
    final attackerRows = <Map<String, dynamic>>[];
    final defenderRows = <Map<String, dynamic>>[];

    await _db.runTransaction<void>((tx) async {
      result = null;
      error = null;
      attackerRows.clear();
      defenderRows.clear();

      // Every read first, then the writes.
      final targetSnap = await tx.get(targetRef);
      final attackerSnap = await tx.get(attackerRef);
      final borderSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in borderRefs) {
        borderSnaps.add(await tx.get(ref));
      }
      final supportSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in supportRefs) {
        supportSnaps.add(await tx.get(ref));
      }

      final fleetSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in fleetRefs) {
        fleetSnaps.add(await tx.get(ref));
      }

      final targetData = targetSnap.data();
      final defenderId = targetData?['ownerId'] as String?;
      DocumentReference<Map<String, dynamic>>? defenderRef;
      DocumentSnapshot<Map<String, dynamic>>? defenderSnap;
      if (defenderId != null && defenderId != uid) {
        defenderRef = _playerRef(gameId, defenderId);
        defenderSnap = await tx.get(defenderRef);
      }

      final storageSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final id in storageIds) {
        storageSnaps.add(await tx.get(_provincesRef(gameId).doc(id)));
      }

      if (!attackerSnap.exists) {
        error = 'Player not found.';
        return;
      }
      if (defenderId == null) {
        error = "This province isn't owned by another player.";
        return;
      }
      if (defenderId == uid) {
        error = "You can't attack your own province.";
        return;
      }

      final now = ServerClock.now();
      final readyAt = PlayerState.fromDoc(attackerSnap).attackReadyAt;
      if (readyAt != null && now.isBefore(readyAt)) {
        final secs = (readyAt.difference(now).inMilliseconds / 1000).ceil();
        error = 'Your troops are still recovering '
            '(${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')} left).';
        return;
      }

      final bordering = [
        for (final snap in borderSnaps)
          if (snap.exists && snap.data()?['ownerId'] == uid) snap,
      ];
      // Fleets resting off the target add their navy.
      final fleets = <ProvinceState>[];
      for (final snap in fleetSnaps) {
        final base = ProvinceState.fromDoc(snap);
        final fleet = base.awayFleet(now);
        if (base.ownerId == uid &&
            fleet != null &&
            fleet.targetId == targetId &&
            fleet.isStationed(now) &&
            GameRules.canAct(base.navy)) {
          fleets.add(base);
        }
      }
      if (bordering.isEmpty && fleets.isEmpty) {
        error = 'None of your provinces border this one.';
        return;
      }

      // Barracks that border a fighting province send their power too.
      final borderingIds = {for (final snap in bordering) snap.id};
      final supporters = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (var i = 0; i < supportSnaps.length; i++) {
        final snap = supportSnaps[i];
        final data = snap.data();
        if (!snap.exists || data?['ownerId'] != uid) continue;
        if (!GameRules.supportsAttacks(_buildingTypeOf(data))) continue;
        if (!GameRules.canAct(_troopsOf(snap))) continue;
        final links = supportLinks[supportIds[i]] ?? const <String>{};
        if (links.any(borderingIds.contains)) supporters.add(snap);
      }
      // Provinces with only 1 power can't attack; they stay as they are.
      final fighters = [
        for (final snap in bordering)
          if (GameRules.canFight(_troopsOf(snap), _buildingTypeOf(snap.data())))
            snap,
        ...supporters,
      ];
      if (fighters.isEmpty && fleets.isEmpty) {
        error = "Provinces with only 1 power or a wall can't attack.";
        return;
      }

      var landPower = 0.0;
      for (final snap in fighters) {
        landPower += _troopsOf(snap);
      }
      var attackerPower = landPower;
      for (final base in fleets) {
        attackerPower += base.navy;
      }
      final fighterIds = <String>{
        for (final s in fighters) s.id,
        for (final b in fleets) b.id,
      }.toList();
      DocumentReference<Map<String, dynamic>> fleetRef(ProvinceState b) =>
          _provincesRef(gameId).doc(b.id);

      // The defender's barracks that border the target send their troops to
      // defend it (the mirror of the attacker's barracks).
      final defenderSupporters = [
        for (final snap in borderSnaps)
          if (fighters.isNotEmpty &&
              snap.exists &&
              snap.data()?['ownerId'] == defenderId &&
              GameRules.supportsAttacks(_buildingTypeOf(snap.data())))
            snap,
      ];
      var supportPower = 0.0;
      for (final snap in defenderSupporters) {
        supportPower += (snap.data()?['troops'] as num?)?.toDouble() ?? 0;
      }

      final defenseMultiplier =
          GameRules.defenseMultiplier(_buildingTypeOf(targetData));
      final defenderRaw = (targetData?['troops'] as num?)?.toDouble() ?? 0;
      // The fortress bonus only applies to the target's own troops.
      final defenderPower = defenderRaw * defenseMultiplier + supportPower;

      // Pure subtraction, no luck. A tie goes to the defender.
      // Mines: the defender's trap wipes out the whole attack, whatever the
      // numbers say.
      final trapped = GameRules.isTrap(_buildingTypeOf(targetData));
      final won = !trapped && attackerPower > defenderPower;

      final attackedAt = Timestamp.fromDate(now);
      final stamp = FieldValue.serverTimestamp();
      final loot = won
          ? _lootOf(
              victimSnap: defenderSnap,
              target: targetSnap,
              storage: storageSnaps,
              now: now,
            )
          : 0.0;

      if (won) {
        // What is left after the fight (X - Y) is normalized: split equally
        // between the fighting provinces and the annexed one. Barracks are
        // left out of the split; their troops were pooled into the attack,
        // so they end up empty.
        // Every fighting province, barracks included, shares the leftover
        // with the annexed province: whole numbers, nothing lost, rounding
        // favors the attackers (5 power -> 3 stay, 2 go to the new province).
        final leftover = attackerPower - defenderPower;
        final split =
            _splitPower(leftover, fighters.length + fleets.length);
        final shareOf = {
          for (var i = 0; i < fighters.length; i++)
            fighters[i].id: split.holders[i],
        };
        final annexedTroops = split.annexed;
        for (final snap in fighters) {
          tx.update(snap.reference, {
            'troops': shareOf[snap.id] ?? 1,
            'troopsUpdatedAt': stamp,
          });
          attackerRows.add({
            'id': snap.id,
            'before': _troopsOf(snap),
            'after': shareOf[snap.id] ?? 1,
          });
        }
        // Surviving navy sails home.
        for (var i = 0; i < fleets.length; i++) {
          final base = fleets[i];
          final left = split.holders[fighters.length + i];
          tx.update(fleetRef(base), {
            'navy': left,
            'fleet.returnAt':
                Timestamp.fromDate(now.add(base.fleet!.travelTime)),
          });
          attackerRows.add({'id': base.id, 'before': base.navy, 'after': left});
        }
        defenderRows.add({
          'id': targetId,
          'before': defenderRaw,
          'after': annexedTroops,
          'target': true,
        });
        // The defending barracks committed everything and lost it, except
        // for 1 power: a province is never left at 0.
        for (final snap in defenderSupporters) {
          tx.update(snap.reference, {'troops': 1, 'troopsUpdatedAt': stamp});
          defenderRows.add({
            'id': snap.id,
            'before': _troopsOf(snap),
            'after': 1,
          });
        }


        final incomeDelta = _buildingIncomeOf(targetData, targetId);
        // Markets next door: the attacker's trade with one more territory,
        // the defender's with one fewer.
        // The building survives, under new management.
        final taken = _handOver(targetData, targetId, borderSnaps, uid);
        final shift = _shiftTrades(
          tx,
          borderSnaps,
          fromOwner: defenderId,
          toOwner: uid,
          capturedBuildingType: _buildingTypeOf(targetData),
          keepsBuilding: taken.building['type'] != 'none',
        );
        tx.update(targetRef, {
          'ownerId': uid,
          'troops': annexedTroops,
          'troopsUpdatedAt': stamp,
          'navy': 0,
          'fleet': FieldValue.delete(),
          'building': taken.building,
        });
        tx.update(attackerRef, {
          ..._settledIncomeUpdate(
            attackerSnap,
            owned: _ownedCount(attackerSnap) + 1,
            buildingIncome:
                _buildingIncome(attackerSnap) + shift.gain + taken.income,
            now: now,
            spend: -loot,
          ),
          'lastAttackAt': attackedAt,
          // Leaderboard: one more battle won, and a kill if this took the
          // defender's last territory.
          'victories': FieldValue.increment(1),
          if (defenderSnap != null &&
              defenderSnap.exists &&
              _ownedCount(defenderSnap) - 1 <= 0)
            'kills': FieldValue.increment(1),
        });
        if (defenderRef != null && defenderSnap != null && defenderSnap.exists) {
          tx.update(
            defenderRef,
            _settledIncomeUpdate(
              defenderSnap,
              owned: _ownedCount(defenderSnap) - 1,
              buildingIncome:
                  _buildingIncome(defenderSnap) - incomeDelta - shift.loss,
              now: now,
              spend: loot,
            ),
          );
        }

        result = AttackResult(
          won: true,
          attackerPower: attackerPower,
          defenderPower: defenderPower,
          fighterIds: fighterIds,
          defenderSupportIds: [for (final s in defenderSupporters) s.id],
          powerAfter: leftover,
          defenderPowerLeft: 0,
        );
      } else if (trapped) {
        // Every troop that took part dies (a province keeps 1 power, it is
        // never left at 0). The mines are used up; the defence is untouched.
        for (final snap in fighters) {
          tx.update(snap.reference, {'troops': 1, 'troopsUpdatedAt': stamp});
          attackerRows.add({
            'id': snap.id,
            'before': _troopsOf(snap),
            'after': 1,
          });
        }
        for (final base in fleets) {
          tx.update(fleetRef(base), {'navy': 0, 'fleet': FieldValue.delete()});
          attackerRows.add({'id': base.id, 'before': base.navy, 'after': 0});
        }
        tx.update(targetRef, {
          'building': {'type': 'none', 'level': 0},
        });
        defenderRows.insert(0, {
          'id': targetId,
          'before': defenderRaw,
          'after': defenderRaw,
          'target': true,
        });
        tx.update(attackerRef, {'lastAttackAt': attackedAt});
        if (defenderRef != null && defenderSnap != null && defenderSnap.exists) {
          tx.update(defenderRef, {'victories': FieldValue.increment(1)});
        }
        result = AttackResult(
          won: false,
          attackerPower: attackerPower,
          defenderPower: defenderPower,
          fighterIds: fighterIds,
          powerAfter: 0,
          defenderPowerLeft: defenderRaw,
          buildingDestroyed: true,
          trapped: true,
        );
      } else {
        // Every fighter loses a share of its troops (75%); the defence loses
        // the same total amount, spread over the target and the supporting
        // barracks in proportion to what each one had (so a fortress doesn't
        // inflate what is left).
        final lost = attackerPower * GameRules.failedAttackLossShare;
        final remaining = max(0.0, defenderPower - lost);
        final keep = defenderPower <= 0 ? 0.0 : remaining / defenderPower;
        final left = max(1.0, defenderRaw * keep);
        // Every fighting province keeps at least 1 power. The rest of the
        // survivors (25% of everything that attacked) pull back into the
        // strongest provinces first, each keeping at most what it had.
        var spare = max(
            0.0,
            landPower * (1 - GameRules.failedAttackLossShare) -
                fighters.length);
        final byStrength = [...fighters]
          ..sort((a, b) => _troopsOf(b).compareTo(_troopsOf(a)));
        for (final snap in byStrength) {
          final had = _troopsOf(snap);
          final extra = min(spare, max(0.0, had - 1));
          spare -= extra;
          tx.update(snap.reference, {
            'troops': 1 + extra,
            'troopsUpdatedAt': stamp,
          });
          attackerRows.add({
            'id': snap.id,
            'before': had,
            'after': 1 + extra,
          });
        }
        // Fleets lose the same share and stay on station.
        for (final base in fleets) {
          final left = base.navy * (1 - GameRules.failedAttackLossShare);
          tx.update(fleetRef(base), {'navy': left});
          attackerRows.add({'id': base.id, 'before': base.navy, 'after': left});
        }
        for (final snap in defenderSupporters) {
          final had = (snap.data()?['troops'] as num?)?.toDouble() ?? 0;
          tx.update(snap.reference, {
            'troops': max(1.0, had * keep),
            'troopsUpdatedAt': stamp,
          });
          defenderRows.add({
            'id': snap.id,
            'before': had,
            'after': max(1.0, had * keep),
          });
        }
        tx.update(targetRef, {'troops': left, 'troopsUpdatedAt': stamp});
        defenderRows.insert(0, {
          'id': targetId,
          'before': defenderRaw,
          'after': left,
          'target': true,
        });
        tx.update(attackerRef, {'lastAttackAt': attackedAt});
        // The defender held: that is a victory for them too.
        if (defenderRef != null && defenderSnap != null && defenderSnap.exists) {
          tx.update(defenderRef, {'victories': FieldValue.increment(1)});
        }

        result = AttackResult(
          won: false,
          attackerPower: attackerPower,
          defenderPower: defenderPower,
          fighterIds: fighterIds,
          defenderSupportIds: [for (final s in defenderSupporters) s.id],
          powerAfter: attackerPower - lost,
          defenderPowerLeft: left,
        );
      }

      // Tell everyone in the game, so they can watch the invasion too.
      final r = result;
      if (r != null) {
        tx.set(_gameRef(gameId).collection('events').doc(), {
          'type': 'attack',
          if (fleets.isNotEmpty) 'naval': true,
          'actorId': uid,
          'actorName': _nameOf(attackerSnap),
          'actorColor': _colorOf(attackerSnap),
          'attackerId': uid,
          'defenderId': defenderId,
          'defenderName': _nameOf(defenderSnap),
          'defenderColor': _colorOf(defenderSnap),
          'targetId': targetId,
          'won': r.won,
          'fighterIds': r.fighterIds,
          'defenderSupportIds': r.defenderSupportIds,
          'at': FieldValue.serverTimestamp(),
        });

        // Losing the last territory removes the defender from the map.
        if (r.won &&
            defenderSnap != null &&
            defenderSnap.exists &&
            _ownedCount(defenderSnap) - 1 <= 0) {
          _logEvent(tx, gameId, 'eliminated', {
            'actorId': uid,
            'actorName': _nameOf(attackerSnap),
            'actorColor': _colorOf(attackerSnap),
            'victimId': defenderId,
            'victimName': _nameOf(defenderSnap),
            'victimColor': _colorOf(defenderSnap),
            'targetId': targetId,
          });
        }

        // The same report goes into both players' personal Updates feed.
        final report = {
          'type': 'attack',
          if (fleets.isNotEmpty) 'naval': true,
          'attackerId': uid,
          'defenderId': defenderId,
          'targetId': targetId,
          'won': r.won,
          'attackerPower': attackerPower,
          'defenderPower': defenderPower,
          'defenseMultiplier': defenseMultiplier,
          'targetBuilding': _buildingTypeOf(targetData),
          'loot': loot,
          'attackers': attackerRows,
          'defenders': defenderRows,
          'at': FieldValue.serverTimestamp(),
        };
        tx.set(attackerRef.collection('updates').doc(), report);
        tx.set(_playerRef(gameId, defenderId).collection('updates').doc(), report);
      }
    });

    final failure = error;
    if (failure != null) throw GameActionException(failure);
    final outcome = result;
    if (outcome == null) throw const GameActionException('Attack failed.');
    return outcome;
  }

  /// Claims the unclaimed coastal province [provinceId] with the naval base
  /// in [baseId] (the caller checks the range). Costs [GameRules.claimCost]
  /// gold and 1 navy, which becomes the new province's 1 power. Like a land
  /// claim it neither waits for nor starts the attack cooldown. Throws
  /// [GameActionException] if it isn't allowed.
  Future<void> navalClaim({
    required String gameId,
    required String uid,
    required String baseId,
    required String provinceId,
    required Iterable<String> neighborIds,
  }) async {
    final provinceRef = _provincesRef(gameId).doc(provinceId);
    final baseRef = _provincesRef(gameId).doc(baseId);
    final playerRef = _playerRef(gameId, uid);
    final borderRefs = [
      for (final id in neighborIds.toSet())
        if (id != provinceId) _provincesRef(gameId).doc(id),
    ];

    final error = await _db.runTransaction<String?>((tx) async {
      final provinceSnap = await tx.get(provinceRef);
      final baseSnap = await tx.get(baseRef);
      final playerSnap = await tx.get(playerRef);
      final borderSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in borderRefs) {
        borderSnaps.add(await tx.get(ref));
      }

      final data = provinceSnap.data();
      final baseData = baseSnap.data();
      if (!playerSnap.exists) return 'Player not found.';
      if (!baseSnap.exists ||
          baseData?['ownerId'] != uid ||
          GameRules.navalRadiusOf(_buildingTypeOf(baseData)) <= 0) {
        return 'You need a naval base here.';
      }
      if (data?['ownerId'] != null) return 'This province is already owned.';
      if (!TerritoryTypes.isCoastal(provinceId)) {
        return 'A navy can only claim coastal territories.';
      }
      final navy = (baseData?['navy'] as num?)?.toDouble() ?? 0;
      if (!GameRules.canAct(navy)) return 'Your navy is too weak.';

      final now = ServerClock.now();
      final fleet = ProvinceState.fromDoc(baseSnap).awayFleet(now);
      if (fleet == null ||
          fleet.targetId != provinceId ||
          !fleet.isStationed(now)) {
        return 'Your fleet is not there yet.';
      }
      final cost = GameRules.claimCostFor(_ownedCount(playerSnap));
      if (PlayerState.fromDoc(playerSnap).goldAt(now) < cost) {
        return 'Not enough gold.';
      }

      final stamp = FieldValue.serverTimestamp();
      // The job is done: the fleet heads home.
      tx.update(baseRef, {
        'navy': navy - 1,
        'fleet.returnAt': Timestamp.fromDate(now.add(fleet.travelTime)),
      });
      if (provinceSnap.exists) {
        tx.update(provinceRef, {
          'ownerId': uid,
          'troops': 1,
          'troopsUpdatedAt': stamp,
          'navy': 0,
          'building': {'type': 'none', 'level': 0},
        });
      } else {
        tx.set(provinceRef, {
          'ownerId': uid,
          'troops': 1,
          'troopsUpdatedAt': stamp,
          'navy': 0,
          'building': {'type': 'none', 'level': 0},
        });
      }
      final shift = _shiftTrades(
        tx,
        borderSnaps,
        fromOwner: null,
        toOwner: uid,
      );
      tx.update(playerRef, {
        ..._settledIncomeUpdate(
          playerSnap,
          owned: _ownedCount(playerSnap) + 1,
          buildingIncome:
              _buildingIncome(playerSnap) +
                  _buildingIncomeOf(data, provinceId) +
                  shift.gain,
          now: now,
          spend: cost.toDouble(),
        ),
      });
      _logEvent(tx, gameId, 'annex', {
        'actorId': uid,
        'actorName': _nameOf(playerSnap),
        'actorColor': _colorOf(playerSnap),
        'targetId': provinceId,
      });
      return null;
    });

    if (error != null) throw GameActionException(error);
  }

  /// Buys a bordering unclaimed province for [GameRules.claimCost] gold.
  /// [neighborIds] are the province's bordering provinces (from the map
  /// geometry plus sea links); at least one must belong to [uid]. Claiming
  /// neither waits for nor starts the attack cooldown. Throws
  /// [GameActionException] if it isn't allowed.
  ///
  /// Provinces with only 1 power can't claim. The new province's power comes
  /// from the bordering non-barracks provinces with 2+ power (they split
  /// equally with it). If there are none, a bordering barracks with 2+ power
  /// gives it 1 power and keeps the rest (10 becomes 9). With neither, the
  /// claim is refused.
  ///
  /// NOTE: runs on the client for now, like the other actions.
  Future<void> claimUnclaimedProvince({
    required String gameId,
    required String uid,
    required String provinceId,
    required Iterable<String> neighborIds,
  }) async {
    final provinceRef = _provincesRef(gameId).doc(provinceId);
    final playerRef = _playerRef(gameId, uid);
    final borderRefs = [
      for (final id in neighborIds.toSet())
        if (id != provinceId) _provincesRef(gameId).doc(id),
    ];

    final error = await _db.runTransaction<String?>((tx) async {
      final provinceSnap = await tx.get(provinceRef);
      final playerSnap = await tx.get(playerRef);
      final borderSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in borderRefs) {
        borderSnaps.add(await tx.get(ref));
      }

      final data = provinceSnap.data();
      if (!playerSnap.exists) return 'Player not found.';
      if (data?['ownerId'] != null) return 'This province is already owned.';

      final now = ServerClock.now();
      final player = PlayerState.fromDoc(playerSnap);

      final bordersMine = borderSnaps.any(
        (snap) => snap.exists && snap.data()?['ownerId'] == uid,
      );
      if (!bordersMine) return 'None of your provinces border this one.';

      // Only provinces with 2+ power can claim (1 power stays as garrison).
      final sharing = [
        for (final snap in borderSnaps)
          if (snap.exists &&
              snap.data()?['ownerId'] == uid &&
              !GameRules.supportsAttacks(_buildingTypeOf(snap.data())) &&
              GameRules.canFight(_troopsOf(snap), _buildingTypeOf(snap.data())))
            snap,
      ];
      // No such province: a bordering barracks can pay for the claim instead.
      DocumentSnapshot<Map<String, dynamic>>? barracks;
      if (sharing.isEmpty) {
        for (final snap in borderSnaps) {
          if (!snap.exists ||
              snap.data()?['ownerId'] != uid ||
              !GameRules.supportsAttacks(_buildingTypeOf(snap.data())) ||
              !GameRules.canAct(_troopsOf(snap))) {
            continue;
          }
          if (barracks == null || _troopsOf(snap) > _troopsOf(barracks)) {
            barracks = snap;
          }
        }
        if (barracks == null) return "Provinces with only 1 power can't claim.";
      }

      final cost = GameRules.claimCostFor(_ownedCount(playerSnap));
      if (player.goldAt(now) < cost) return 'Not enough gold.';

      final stamp = FieldValue.serverTimestamp();
      final double share;
      if (barracks != null) {
        // The barracks keeps everything except the 1 power it hands over.
        share = 1;
        tx.update(barracks.reference, {
          'troops': _troopsOf(barracks) - 1,
          'troopsUpdatedAt': stamp,
        });
      } else {
        // Normalize troops: the claiming provinces and the new province
        // share their troops equally. Everyone has 2+ power, so each ends
        // up with at least 1.
        var pool = 0.0;
        for (final snap in sharing) {
          pool += _troopsOf(snap);
        }
        final split = _splitPower(pool, sharing.length);
        share = split.annexed;
        for (var i = 0; i < sharing.length; i++) {
          tx.update(sharing[i].reference, {
            'troops': split.holders[i],
            'troopsUpdatedAt': stamp,
          });
        }
      }

      if (provinceSnap.exists) {
        tx.update(provinceRef, {
          'ownerId': uid,
          'troops': share,
          'troopsUpdatedAt': stamp,
        });
      } else {
        tx.set(provinceRef, {
          'ownerId': uid,
          'troops': share,
          'troopsUpdatedAt': stamp,
          'building': {'type': 'none', 'level': 0},
        });
      }
      // Markets next door now trade with the new territory.
      final shift = _shiftTrades(
        tx,
        borderSnaps,
        fromOwner: null,
        toOwner: uid,
      );
      tx.update(playerRef, {
        ..._settledIncomeUpdate(
          playerSnap,
          owned: _ownedCount(playerSnap) + 1,
          buildingIncome:
              _buildingIncome(playerSnap) +
                  _buildingIncomeOf(data, provinceId) +
                  shift.gain,
          now: now,
          spend: cost.toDouble(),
        ),
      });
      _logEvent(tx, gameId, 'annex', {
        'actorId': uid,
        'actorName': _nameOf(playerSnap),
        'actorColor': _colorOf(playerSnap),
        'targetId': provinceId,
      });
      return null;
    });

    if (error != null) throw GameActionException(error);
  }

  /// Gives up a territory with no building: it turns neutral and its power
  /// is split evenly among the player's bordering territories (lost if there
  /// are none). A player can't abandon their last territory. Throws
  /// [GameActionException] if it isn't allowed.
  Future<void> abandonProvince({
    required String gameId,
    required String uid,
    required String provinceId,
    required Iterable<String> neighborIds,
  }) async {
    final provinceRef = _provincesRef(gameId).doc(provinceId);
    final playerRef = _playerRef(gameId, uid);
    final borderRefs = [
      for (final id in neighborIds.toSet())
        if (id != provinceId) _provincesRef(gameId).doc(id),
    ];

    final error = await _db.runTransaction<String?>((tx) async {
      final provinceSnap = await tx.get(provinceRef);
      final playerSnap = await tx.get(playerRef);
      final borderSnaps = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final ref in borderRefs) {
        borderSnaps.add(await tx.get(ref));
      }

      final data = provinceSnap.data();
      if (!playerSnap.exists) return 'Player not found.';
      if (data?['ownerId'] != uid) return "You don't own this territory.";
      final building = data?['building'];
      final hidden = building is Map && building['insurgent'] == true;
      if (_buildingTypeOf(data) != 'none' && !hidden) {
        return 'Destroy the building first.';
      }
      if (_ownedCount(playerSnap) <= 1) {
        return "You can't abandon your only territory.";
      }

      // Markets next door lose a partner.
      final shift = _shiftTrades(
        tx,
        borderSnaps,
        fromOwner: uid,
        toOwner: '',
      );
      // Its power moves to the player's bordering territories, in whole
      // numbers as equal as possible.
      final heirs = [
        for (final snap in borderSnaps)
          if (snap.data()?['ownerId'] == uid) snap,
      ];
      final power = _troopsOf(provinceSnap);
      if (heirs.isNotEmpty && power > 0) {
        final base = (power / heirs.length).floorToDouble();
        var extra = power - base * heirs.length;
        for (final snap in heirs) {
          final bonus = min(1.0, extra);
          extra -= bonus;
          tx.update(snap.reference, {
            'troops': _troopsOf(snap) + base + bonus,
            'troopsUpdatedAt': FieldValue.serverTimestamp(),
          });
        }
      }
      tx.set(provinceRef, {
        'ownerId': null,
        'troops': 0,
        'troopsUpdatedAt': FieldValue.serverTimestamp(),
        'building': {'type': 'none', 'level': 0},
      });
      tx.update(
        playerRef,
        _settledIncomeUpdate(
          playerSnap,
          owned: _ownedCount(playerSnap) - 1,
          buildingIncome: _buildingIncome(playerSnap) - shift.loss,
          now: ServerClock.now(),
        ),
      );
      _logEvent(tx, gameId, 'abandon', {
        'actorId': uid,
        'actorName': _nameOf(playerSnap),
        'actorColor': _colorOf(playerSnap),
        'targetId': provinceId,
        // Where the sweep pulls back to.
        'fighterIds': [
          for (final snap in borderSnaps)
            if (snap.data()?['ownerId'] == uid) snap.id,
        ],
      });
      return null;
    });

    if (error != null) throw GameActionException(error);
  }

  // ---------------------------------------------------------------------
  // Join / reconcile
  // ---------------------------------------------------------------------

  /// Recounts the player's provinces and the income of their buildings and
  /// fixes ownedCount / buildingIncome / goldRate if they have drifted (or
  /// were created under an older income rule, or the numbers in [GameRules]
  /// changed). Runs on every launch, so stored income always matches
  /// ownership.
  Future<void> _reconcileTerritoryIncome({
    required String gameId,
    required String uid,
  }) async {
    // Rates depend on the world's map and prices.
    GameRules.applyWorldConfig((await _gameRef(gameId).get()).data());
    final ref = _playerRef(gameId, uid);
    final snap = await ref.get();
    final data = snap.data();
    if (data == null) return;

    final ownedDocs =
        await _provincesRef(gameId).where('ownerId', isEqualTo: uid).get();
    final owned = ownedDocs.docs.length;
    final ownedIds = {for (final doc in ownedDocs.docs) doc.id};

    // Markets earn for the bordering territories the player owns right now,
    // so their 'trades' count is recomputed too.
    final typeOf = {
      for (final doc in ownedDocs.docs) doc.id: _buildingTypeOf(doc.data()),
    };
    final batch = _db.batch();
    var tradeFixes = 0;
    var income = 0.0;
    for (final doc in ownedDocs.docs) {
      final docData = doc.data();
      final building = docData['building'];
      if (building is Map) {
        final def = GameRules.buildingById(building['type'] as String? ?? '');
        if (def != null && def.tradesWithNeighbors) {
          final neighbors =
              (building['neighbors'] as List?)?.cast<String>() ?? const [];
          final trades = neighbors
              .where((n) =>
                  ownedIds.contains(n) &&
                  def.countsAsPartner(typeOf[n] ?? 'none'))
              .length;
          if (trades != ((building['trades'] as num?)?.toInt() ?? 0)) {
            batch.update(doc.reference, {'building.trades': trades});
            tradeFixes++;
          }
          income += def.incomeFor(trades, doc.id);
          continue;
        }
      }
      income += _buildingIncomeOf(docData, doc.id);
    }
    if (tradeFixes > 0) await batch.commit();

    // Insurgent income covers neighbours too: syncInsurgentIncome owns it.
    if (data['insurgentIn'] is String) return;

    final storedCount = (data['ownedCount'] as num?)?.toInt();
    final storedIncome = (data['buildingIncome'] as num?)?.toDouble();
    final storedRate = (data['goldRate'] as num?)?.toDouble();
    final expectedRate =
        GameRules.incomeRate(territories: owned, buildingIncome: income);
    final inSync = storedCount == owned &&
        storedIncome != null &&
        (storedIncome - income).abs() < 1e-9 &&
        storedRate != null &&
        (storedRate - expectedRate).abs() < 1e-9;
    if (inSync) return;

    await ref.update(
      _settledIncomeUpdate(
        snap,
        owned: owned,
        buildingIncome: income,
        now: ServerClock.now(),
      ),
    );
    debugPrint('Income reconciled: $owned territories, '
        '${income.toStringAsFixed(4)} gold/s from buildings');
  }

  /// True if a world with this id exists. Worlds are created by hand in the
  /// database; the app never creates one.
  Future<bool> worldExists(String gameId) async {
    final snap = await _gameRef(gameId).get();
    return snap.exists;
  }

  /// True if [uid] has already joined the world (picked a name and color).
  Future<bool> playerExists({
    required String gameId,
    required String uid,
  }) async {
    final snap = await _playerRef(gameId, uid).get();
    return snap.exists;
  }

  /// The player's document, or null if [uid] hasn't joined the world.
  Future<PlayerState?> fetchPlayer({
    required String gameId,
    required String uid,
  }) async {
    final snap = await _playerRef(gameId, uid).get();
    return snap.exists ? PlayerState.fromDoc(snap) : null;
  }

  /// Re-checks a returning player's territory count and building income
  /// against the provinces they actually own, fixing the income rate if it
  /// drifted.
  Future<void> reconcileIncome({
    required String gameId,
    required String uid,
  }) =>
      _reconcileTerritoryIncome(gameId: gameId, uid: uid);

  /// The attack that took [uid]'s most recent territory: the newest entry in
  /// their feed that was a won attack against them. Null if there is none.
  Future<UpdateEntry?> lastInvasion({
    required String gameId,
    required String uid,
  }) async {
    final snap = await _playerRef(gameId, uid)
        .collection('updates')
        .orderBy('at', descending: true)
        .limit(30)
        .get();
    for (final doc in snap.docs) {
      final entry = UpdateEntry.fromDoc(doc);
      if (entry.type == UpdateType.attack &&
          entry.won &&
          entry.defenderId == uid) {
        return entry;
      }
    }
    return null;
  }

  /// Puts a player who lost every territory back into the world: a random
  /// free country from [spawnCandidates], with [GameRules.startingTroops]
  /// power, and their gold reset to [GameRules.startingGold]. Returns the id
  /// of that country.
  ///
  /// Throws [GameActionException] if the player still owns a territory, never
  /// joined this world, or no candidate is free.
  Future<String> respawn({
    required String gameId,
    required String uid,
    required List<String> spawnCandidates,
  }) async {
    final playerRef = _playerRef(gameId, uid);

    final stillOwns = await _provincesRef(gameId)
        .where('ownerId', isEqualTo: uid)
        .limit(1)
        .get();
    if (stillOwns.docs.isNotEmpty) {
      throw const GameActionException('You still own a territory.');
    }

    final candidates = [...spawnCandidates]..shuffle();
    for (final provinceId in candidates) {
      final provinceRef = _provincesRef(gameId).doc(provinceId);

      final spawned = await _db.runTransaction<bool>((tx) async {
        final playerSnap = await tx.get(playerRef);
        if (!playerSnap.exists) {
          throw const GameActionException('You have not joined this world.');
        }
        final provinceSnap = await tx.get(provinceRef);
        if (provinceSnap.exists && provinceSnap.data()?['ownerId'] != null) {
          return false; // taken, try the next one
        }

        tx.set(provinceRef, {
          'ownerId': uid,
          'troops': GameRules.startingTroops,
          'troopsUpdatedAt': FieldValue.serverTimestamp(),
          'building': {'type': 'none', 'level': 0},
        });
        _logEvent(tx, gameId, 'respawn', {
          'actorId': uid,
          'actorName': _nameOf(playerSnap),
          'actorColor': _colorOf(playerSnap),
          'targetId': provinceId,
        });
        tx.update(playerRef, {
          'gold': GameRules.startingGold.toDouble(),
          'goldUpdatedAt': FieldValue.serverTimestamp(),
          'ownedCount': 1,
          'buildingIncome': 0.0,
          'goldRate': GameRules.incomeRate(territories: 1, buildingIncome: 0),
        });
        return true;
      });

      if (spawned) return provinceId;
    }
    throw const GameActionException('There is no free country to respawn in.');
  }


  // ---------------------------------------------------------------------
  // Insurgency
  // ---------------------------------------------------------------------

  /// Puts a player who lost every territory back into the world as a secret
  /// insurgent hiding in [provinceId], a territory somebody else owns. They
  /// get [GameRules.startingGold] and the income of the building there (if
  /// any). Nothing is announced in the world Log.
  ///
  /// Throws [GameActionException] if the player still owns a territory, is
  /// already an insurgent, or the territory has no owner to hide from.
  Future<void> respawnAsInsurgent({
    required String gameId,
    required String uid,
    required String provinceId,
  }) async {
    final playerRef = _playerRef(gameId, uid);
    final provinceRef = _provincesRef(gameId).doc(provinceId);

    final stillOwns = await _provincesRef(gameId)
        .where('ownerId', isEqualTo: uid)
        .limit(1)
        .get();
    if (stillOwns.docs.isNotEmpty) {
      throw const GameActionException('You still own a territory.');
    }

    final error = await _db.runTransaction<String?>((tx) async {
      final playerSnap = await tx.get(playerRef);
      if (!playerSnap.exists) return 'You have not joined this world.';
      if (playerSnap.data()?['insurgentIn'] != null) {
        return 'You are already an insurgent.';
      }
      final provinceSnap = await tx.get(provinceRef);
      final data = provinceSnap.data();
      final owner = data?['ownerId'] as String?;
      if (!provinceSnap.exists || owner == uid) {
        return "You can't hide there. Pick another territory.";
      }
      final income = _buildingIncomeOf(data, provinceId, forInsurgent: true);
      tx.update(playerRef, {
        'gold': GameRules.startingGold.toDouble(),
        'goldUpdatedAt': FieldValue.serverTimestamp(),
        'ownedCount': 0,
        'buildingIncome': income,
        'goldRate': GameRules.incomeRate(territories: 0, buildingIncome: income),
        'insurgentIn': provinceId,
        'insurgentSince': FieldValue.serverTimestamp(),
        'insurgentExtra': FieldValue.delete(),
      });
      return null;
    });
    if (error != null) throw GameActionException(error);
  }

  /// Builds [building] in the insurgent's hideout. The territory's owner can
  /// see it, but only the insurgent earns from it.
  Future<void> constructInsurgentBuilding({
    required String gameId,
    required String uid,
    required BuildingDef building,
  }) async {
    final playerRef = _playerRef(gameId, uid);
    final error = await _db.runTransaction<String?>((tx) async {
      final playerSnap = await tx.get(playerRef);
      final provinceId = playerSnap.data()?['insurgentIn'] as String?;
      if (!playerSnap.exists || provinceId == null) {
        return 'You are not an insurgent.';
      }
      final provinceRef = _provincesRef(gameId).doc(provinceId);
      final provinceSnap = await tx.get(provinceRef);
      final data = provinceSnap.data();
      if (!provinceSnap.exists || data?['ownerId'] == null) {
        return 'This territory is no longer held by anyone.';
      }
      if (_buildingTypeOf(data) != 'none') {
        return 'This territory already has a building.';
      }
      if (!GameRules.insurgentCanBuild(building) ||
          !GameRules.canBuildHere(building, provinceId, neighbors: 1)) {
        return "You can't build a ${building.name} here.";
      }
      final now = ServerClock.now();
      final price = building.cost;
      if (PlayerState.fromDoc(playerSnap).goldAt(now) < price) {
        return 'Not enough gold.';
      }
      tx.update(provinceRef, {
        'building': {
          'type': building.id,
          'level': 1,
          'insurgent': true,
        },
      });
      tx.update(
        playerRef,
        _settledIncomeUpdate(
          playerSnap,
          owned: 0,
          buildingIncome:
              _buildingIncome(playerSnap) + building.incomeFor(0, provinceId),
          now: now,
          spend: price.toDouble(),
        ),
      );
      return null;
    });
    if (error != null) throw GameActionException(error);
  }

  /// Recounts an insurgent's income: the buildings in every hideout plus
  /// those in all bordering territories. The owners lose nothing. Does
  /// nothing for a non-insurgent.
  Future<void> syncInsurgentIncome({
    required String gameId,
    required String uid,
    required Set<String> Function(String id) neighborsOf,
  }) async {
    final playerRef = _playerRef(gameId, uid);
    await _db.runTransaction<void>((tx) async {
      final playerSnap = await tx.get(playerRef);
      if (!playerSnap.exists || _ownedCount(playerSnap) > 0) return;
      final zones = PlayerState.fromDoc(playerSnap).insurgentZones;
      if (zones.isEmpty) return;
      final ids = {...zones, for (final z in zones) ...neighborsOf(z)};
      var income = 0.0;
      for (final id in ids) {
        final snap = await tx.get(_provincesRef(gameId).doc(id));
        if (snap.exists) {
          income += _buildingIncomeOf(snap.data(), id,
              forInsurgent: zones.contains(id));
        }
      }
      if ((_buildingIncome(playerSnap) - income).abs() < 1e-9) return;
      tx.update(
        playerRef,
        _settledIncomeUpdate(
          playerSnap,
          owned: 0,
          buildingIncome: income,
          now: ServerClock.now(),
        ),
      );
    });
  }

  /// Spreads the insurgency into [provinceId], which must border a hideout.
  /// Returns true if that was one too many: the caller must then
  /// [overthrow] with force.
  Future<bool> expandInsurgency({
    required String gameId,
    required String uid,
    required String provinceId,
    required Set<String> Function(String id) neighborsOf,
  }) async {
    final playerRef = _playerRef(gameId, uid);
    var tooFar = false;
    final error = await _db.runTransaction<String?>((tx) async {
      final playerSnap = await tx.get(playerRef);
      if (!playerSnap.exists) return 'You have not joined this world.';
      final me = PlayerState.fromDoc(playerSnap);
      final zones = me.insurgentZones;
      if (zones.isEmpty) return 'You are not an insurgent.';
      if (zones.contains(provinceId) ||
          !zones.any((z) => neighborsOf(z).contains(provinceId))) {
        return 'Pick a territory bordering your insurgency.';
      }
      final snap = await tx.get(_provincesRef(gameId).doc(provinceId));
      if (!snap.exists) return "You can't spread there.";
      final now = ServerClock.now();
      if (me.goldAt(now) < GameRules.insurgencyExpandCost) {
        return 'Not enough gold.';
      }
      tooFar = zones.length >= GameRules.insurgencyMaxZones;
      final ready = me.overthrowReadyAt;
      if (tooFar && (ready == null || now.isBefore(ready))) {
        return 'You can spread to a 4th territory only after 3 hours.';
      }
      tx.update(playerRef, {
        ..._settledIncomeUpdate(
          playerSnap,
          owned: 0,
          buildingIncome: _buildingIncome(playerSnap),
          now: now,
          spend: GameRules.insurgencyExpandCost.toDouble(),
        ),
        'insurgentExtra': FieldValue.arrayUnion([provinceId]),
      });
      return null;
    });
    if (error != null) throw GameActionException(error);
    return tooFar;
  }

  /// The insurgent takes their hideout from its owner. Allowed once
  /// [GameRules.overthrowDelay] has passed. The territory keeps its power;
  /// a plain building stays (now earning for the new owner), a market, rig
  /// or other linked building is lost. The old owner is told through their
  /// notifications and the world Log gets a news line.
  Future<void> overthrow({
    required String gameId,
    required String uid,
    required Set<String> Function(String id) neighborsOf,
    bool force = false,
  }) async {
    final playerRef = _playerRef(gameId, uid);
    final me = await playerRef.get();
    if (!me.exists) return;
    final zones = PlayerState.fromDoc(me).insurgentZones;
    if (zones.isEmpty) {
      throw const GameActionException('You are not an insurgent.');
    }
    DocumentReference<Map<String, dynamic>> ref(String id) =>
        _provincesRef(gameId).doc(id);

    // Everything that can be looked up beforehand, all at the same time.
    final zoneDocs = await Future.wait([for (final z in zones) ref(z).get()]);
    final victims = {
      for (final doc in zoneDocs)
        if (doc.data()?['ownerId'] case final String owner)
          if (owner != uid) owner,
    };
    final storage = await Future.wait(
        [for (final v in victims) _storageIds(gameId, v)]);
    final ids = {
      ...zones,
      for (final z in zones) ...neighborsOf(z),
      for (final list in storage) ...list,
    };

    // One transaction, so every territory changes hands at the same moment.
    final error = await _db.runTransaction<String?>((tx) async {
      final playerSnap = await tx.get(playerRef);
      if (!playerSnap.exists || playerSnap.data()?['insurgentIn'] == null) {
        return 'You are not an insurgent here.';
      }
      final since = playerSnap.data()?['insurgentSince'];
      if (since is! Timestamp) return 'Try again in a moment.';
      final now = ServerClock.now();
      final readyAt = since.toDate().add(GameRules.overthrowDelay);
      if (!force && now.isBefore(readyAt)) {
        return 'You can overthrow them in '
            '${readyAt.difference(now).inMinutes + 1} minutes.';
      }

      final snaps = <String, DocumentSnapshot<Map<String, dynamic>>>{
        for (final snap
            in await Future.wait([for (final id in ids) tx.get(ref(id))]))
          snap.id: snap,
      };
      String? ownerOf(String id) => snaps[id]?.data()?['ownerId'] as String?;

      final taken = [
        for (final z in zones)
          if (snaps[z]!.exists && ownerOf(z) != uid) z,
      ];
      final hosts = <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final z in taken) {
        final id = ownerOf(z);
        if (id == null || hosts.containsKey(id)) continue;
        final snap = await tx.get(_playerRef(gameId, id));
        if (snap.exists) hosts[id] = snap;
      }

      // Plain buildings survive the takeover, linked ones are lost.
      final kept = {
        for (final z in taken)
          if (_buildingTypeOf(snaps[z]!.data()) != 'none' &&
              GameRules.isPlainBuilding(_buildingTypeOf(snaps[z]!.data())))
            z,
      };

      // --- Money the hosts lose ---
      final gold = {
        for (final h in hosts.entries)
          h.key: PlayerState.fromDoc(h.value).goldAt(now),
      };
      final owned = {
        for (final h in hosts.entries) h.key: _ownedCount(h.value),
      };
      final incomeChange = {for (final id in hosts.keys) id: 0.0};
      final loot = {for (final id in hosts.keys) id: 0.0};
      var myGain = 0.0;
      var myLoot = 0.0;
      final gone = <String>{};
      for (final z in taken) {
        final data = snaps[z]!.data();
        if (kept.contains(z)) {
          myGain += _buildingIncomeOf(data, z, forInsurgent: true);
        }
        final host = ownerOf(z);
        if (host == null || !hosts.containsKey(host)) continue;
        int stored(String type) => ids
            .where((id) =>
                !gone.contains(id) &&
                ownerOf(id) == host &&
                _buildingTypeOf(snaps[id]?.data()) == type)
            .length;
        final share = GameRules.lootFor(
          gold: gold[host]!,
          territories: owned[host]!,
          buildingType: _buildingTypeOf(data),
          vaults: stored(GameRules.vault.id),
          treasuries: stored(GameRules.treasury.id),
        );
        gone.add(z);
        gold[host] = gold[host]! - share;
        owned[host] = owned[host]! - 1;
        loot[host] = loot[host]! + share;
        myLoot += share;
        incomeChange[host] =
            incomeChange[host]! - _buildingIncomeOf(data, z);
      }

      // --- Markets and refineries around the lost territories ---
      final trades = <String, int>{};
      for (final id in ids) {
        if (taken.contains(id)) continue;
        final building = snaps[id]?.data()?['building'];
        final owner = ownerOf(id);
        if (building is! Map || owner == null) continue;
        final def = GameRules.buildingById(building['type'] as String? ?? '');
        if (def == null || !def.tradesWithNeighbors) continue;
        var delta = 0;
        for (final z in neighborsOf(id).where(taken.contains)) {
          final type = _buildingTypeOf(snaps[z]!.data());
          if (ownerOf(z) == owner && def.countsAsPartner(type)) delta--;
          if (owner == uid &&
              def.countsAsPartner(kept.contains(z) ? type : 'none')) {
            delta++;
          }
        }
        if (delta == 0) continue;
        final before = (building['trades'] as num?)?.toInt() ?? 0;
        final after = before + delta < 0 ? 0 : before + delta;
        trades[id] = after;
        final change = def.incomeFor(after, id) - def.incomeFor(before, id);
        if (owner == uid) {
          myGain += change;
        } else if (incomeChange.containsKey(owner)) {
          incomeChange[owner] = incomeChange[owner]! + change;
        }
      }

      // ---- writes ----
      for (final z in taken) {
        tx.update(ref(z), {
          'ownerId': uid,
          if (kept.contains(z))
            'building.insurgent': FieldValue.delete()
          else
            'building': {'type': 'none', 'level': 0},
        });
      }
      for (final entry in trades.entries) {
        tx.update(ref(entry.key), {'building.trades': entry.value});
      }

      final eliminated = [
        for (final id in hosts.keys)
          if (owned[id]! <= 0) id,
      ];
      final mine = _ownedCount(playerSnap);
      tx.update(playerRef, {
        ..._settledIncomeUpdate(
          playerSnap,
          owned: mine + taken.length,
          buildingIncome:
              (mine == 0 ? 0 : _buildingIncome(playerSnap)) + myGain,
          now: now,
          spend: -myLoot,
        ),
        'insurgentIn': FieldValue.delete(),
        'insurgentSince': FieldValue.delete(),
        'insurgentExtra': FieldValue.delete(),
        if (eliminated.isNotEmpty)
          'kills': FieldValue.increment(eliminated.length),
      });

      for (final h in hosts.entries) {
        tx.update(
          _playerRef(gameId, h.key),
          _settledIncomeUpdate(
            h.value,
            owned: owned[h.key]!,
            buildingIncome: _buildingIncome(h.value) + incomeChange[h.key]!,
            now: now,
            spend: loot[h.key]!,
          ),
        );
      }

      for (final z in taken) {
        final host = ownerOf(z);
        _logEvent(tx, gameId, 'overthrow', {
          'actorId': uid,
          'actorName': _nameOf(playerSnap),
          'actorColor': _colorOf(playerSnap),
          if (host != null) ...{
            'defenderId': host,
            'defenderName': _nameOf(hosts[host]),
            'defenderColor': _colorOf(hosts[host]),
          },
          'targetId': z,
        });
      }
      for (final host in eliminated) {
        _logEvent(tx, gameId, 'eliminated', {
          'actorId': uid,
          'actorName': _nameOf(playerSnap),
          'actorColor': _colorOf(playerSnap),
          'victimId': host,
          'victimName': _nameOf(hosts[host]),
          'victimColor': _colorOf(hosts[host]),
          'targetId': taken.lastWhere((z) => ownerOf(z) == host),
        });
      }
      return null;
    });
    if (error != null) throw GameActionException(error);
  }

  /// Removes a player who lost every territory from the world for good by
  /// deleting their player document. They can join again later as a new
  /// player.
  ///
  /// Throws [GameActionException] if the player still owns a territory.
  /// Gives up every territory and leaves the world in one atomic write.
  Future<void> commitDie({
    required String gameId,
    required String uid,
  }) async {
    final owned = await _provincesRef(gameId)
        .where('ownerId', isEqualTo: uid)
        .get(const GetOptions(source: Source.server));
    final batch = _db.batch();
    for (final doc in owned.docs) {
      batch.set(doc.reference, {
        'ownerId': null,
        'troops': 0,
        'troopsUpdatedAt': FieldValue.serverTimestamp(),
        'building': {'type': 'none', 'level': 0},
      });
    }
    batch.delete(_playerRef(gameId, uid));
    await batch.commit();
  }

  Future<void> quitWorld({
    required String gameId,
    required String uid,
  }) async {
    final stillOwns = await _provincesRef(gameId)
        .where('ownerId', isEqualTo: uid)
        .limit(1)
        .get();
    if (stillOwns.docs.isNotEmpty) {
      throw const GameActionException('You still own a territory.');
    }
    await _playerRef(gameId, uid).delete();
  }

  /// Adds a new player to an existing world: creates their document with
  /// [GameRules.startingGold] and gives them a random free country from
  /// [spawnCandidates] (province ids) as their starting territory. Returns
  /// the id of that country.
  ///
  /// A candidate someone else owns by the time the transaction runs is
  /// skipped. Throws [GameActionException] if the player already joined or
  /// no candidate is free.
  Future<String> joinWorld({
    required String gameId,
    required String uid,
    required String displayName,
    required String colorHex,
    required List<String> spawnCandidates,
  }) async {
    final playerRef = _playerRef(gameId, uid);
    final candidates = [...spawnCandidates]..shuffle();

    // The world's own prices (starting gold) and start time. A player who
    // joins before the start waits in the lobby, and their gold only starts
    // growing when the world starts.
    final worldData = (await _gameRef(gameId).get()).data();
    GameRules.applyWorldConfig(worldData);
    final startsAt = startingTimeOf(worldData);
    final goldClock = startsAt != null && startsAt.isAfter(ServerClock.now())
        ? Timestamp.fromDate(startsAt)
        : FieldValue.serverTimestamp();

    // A color belongs to the first player who picked it in this world.
    final taken = await _gameRef(gameId)
        .collection('players')
        .where('colorHex', isEqualTo: colorHex)
        .limit(1)
        .get();
    if (taken.docs.isNotEmpty && taken.docs.first.id != uid) {
      throw const GameActionException('That color is already taken.');
    }

    for (final provinceId in candidates) {
      final provinceRef = _provincesRef(gameId).doc(provinceId);

      final spawned = await _db.runTransaction<bool>((tx) async {
        final playerSnap = await tx.get(playerRef);
        if (playerSnap.exists) {
          throw const GameActionException('You already joined this world.');
        }
        final provinceSnap = await tx.get(provinceRef);
        if (provinceSnap.exists && provinceSnap.data()?['ownerId'] != null) {
          return false; // taken, try the next one
        }

        tx.set(provinceRef, {
          'ownerId': uid,
          'troops': GameRules.startingTroops,
          'troopsUpdatedAt': FieldValue.serverTimestamp(),
          'building': {'type': 'none', 'level': 0},
        });
        _logEvent(tx, gameId, 'join', {
          'actorId': uid,
          'actorName': displayName,
          'actorColor': colorHex,
        });
        tx.set(playerRef, {
          'displayName': displayName,
          'colorHex': colorHex,
          'joinedAt': FieldValue.serverTimestamp(),
          // Idle-style resource: a snapshot plus the time it was taken.
          'gold': GameRules.startingGold.toDouble(),
          'goldUpdatedAt': goldClock,
          'ownedCount': 1,
          'buildingIncome': 0.0,
          'goldRate': GameRules.incomeRate(territories: 1, buildingIncome: 0),
        });
        return true;
      });

      if (spawned) return provinceId;
    }
    throw const GameActionException('There is no free country to start in.');
  }
}