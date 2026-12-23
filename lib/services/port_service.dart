import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';

import '../config/chokepoints.dart';
import '../config/game_rules.dart';
import '../models/player_state.dart';
import '../models/province_state.dart';
import 'server_clock.dart';

/// Port links. A port stores who it wants ('portTo') and who asked ('portBy').
/// Two ports that point at each other are connected.
class PortService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  DocumentReference<Map<String, dynamic>> _province(String game, String id) =>
      _db.collection('games').doc(game).collection('provinces').doc(id);

  static const _producers = {
    'gold_mine', 'fishing_harbor', 'offshore_rig', 'oil_field', 'oil_refinery',
    'island_resort', 'diamond_mine', 'uranium_mine', 'silver_mine',
  };

  /// [owner]'s production in gold per hour, by building type.
  static Map<String, double> production(
      String owner, Map<String, ProvinceState> states) {
    final out = <String, double>{};
    for (final s in states.values) {
      if (s.ownerId != owner || !_producers.contains(s.buildingType)) continue;
      final def = GameRules.buildingById(s.buildingType);
      if (def == null) continue;
      final v = def.incomeFor(s.trades, s.id) * 3600;
      if (v > 0) out[s.buildingType] = (out[s.buildingType] ?? 0) + v;
    }
    return out;
  }

  static bool _mutual(
      ProvinceState port, Map<String, ProvinceState> states) {
    final other = states[port.portTo];
    return other != null &&
        other.buildingType == 'port' &&
        other.ownerId != port.ownerId &&
        other.portTo == port.id;
  }

  static String _key(ProvinceState port) =>
      ([port.id, port.portTo!]..sort()).join('|');

  /// The one link that counts between players [a] and [b] (null = none).
  /// Two players can only have one, so extra pairs are ignored.
  static String? linkBetween(
      String a, String b, Map<String, ProvinceState> states) {
    String? best;
    for (final s in states.values) {
      if (s.ownerId != a ||
          s.buildingType != 'port' ||
          !_mutual(s, states) ||
          states[s.portTo]!.ownerId != b) {
        continue;
      }
      final key = _key(s);
      if (best == null || key.compareTo(best) < 0) best = key;
    }
    return best;
  }

  static bool connected(
          ProvinceState port, Map<String, ProvinceState> states) =>
      _mutual(port, states) &&
      linkBetween(port.ownerId!, states[port.portTo]!.ownerId!, states) ==
          _key(port);

  /// Chokepoint names on each link's sea route, filled in by the map screen
  /// once the route is worked out.
  static final Map<String, Set<String>> passes = {};

  static String keyOf(ProvinceState port) => _key(port);

  /// Chokepoint buildings on the route of [port]'s link.
  static List<ProvinceState> gatesOn(
      ProvinceState port, Map<String, ProvinceState> states) {
    final on = passes[_key(port)] ?? const <String>{};
    return [
      for (final s in states.values)
        if (s.buildingType == 'chokepoint' &&
            s.ownerId != null &&
            on.contains(Chokepoint.at(s.id)?.name))
          s,
    ];
  }

  /// One port of every live link passing through [gate].
  static List<ProvinceState> linksThrough(
          ProvinceState gate, Map<String, ProvinceState> states) =>
      [
        for (final s in states.values)
          if (s.buildingType == 'port' &&
              s.portTo != null &&
              s.id.compareTo(s.portTo!) < 0 &&
              connected(s, states) &&
              gatesOn(s, states).any((g) => g.id == gate.id))
            s,
      ];

  static bool severed(ProvinceState port, Map<String, ProvinceState> states) =>
      gatesOn(port, states).any((g) => g.gateClosed);

  /// Share of its profit that [payer] loses to tolls on [port]'s link.
  /// Nobody pays at their own chokepoint.
  static double tollShare(String payer, ProvinceState port,
      Map<String, ProvinceState> states) {
    var kept = 1.0;
    for (final g in gatesOn(port, states)) {
      if (g.ownerId != payer) kept *= 1 - (g.taxes[_key(port)] ?? 0) / 100;
    }
    return 1 - kept;
  }

  static double _base(ProvinceState port, Map<String, ProvinceState> states) =>
      TradeReport.of(port.ownerId!, states[port.portTo]!.ownerId!, states)
          .profit /
      3600;

  /// Gold per second [gate] collects from both ends of [port]'s link.
  static double tollFrom(ProvinceState gate, ProvinceState port,
      Map<String, ProvinceState> states) {
    if (severed(port, states)) return 0;
    var sum = 0.0;
    for (final payer in [port.ownerId!, states[port.portTo]!.ownerId!]) {
      if (payer == gate.ownerId) continue;
      var rates = 0.0;
      for (final g in gatesOn(port, states)) {
        if (g.ownerId != payer) rates += g.taxes[_key(port)] ?? 0;
      }
      if (rates == 0) continue;
      // Several tolls split what was paid in proportion to their rates.
      sum += tollShare(payer, port, states) *
          (gate.taxes[_key(port)] ?? 0) /
          rates;
    }
    return sum * _base(port, states);
  }

  /// Gold per second a port or chokepoint should be earning right now.
  /// Null = a route is still being worked out.
  static double? incomeOf(
      ProvinceState s, Map<String, ProvinceState> states) {
    if (s.buildingType == 'chokepoint') {
      var sum = 0.0;
      for (final port in linksThrough(s, states)) {
        sum += tollFrom(s, port, states);
      }
      return sum;
    }
    if (!connected(s, states)) return 0;
    if (!passes.containsKey(_key(s))) return null;
    if (severed(s, states)) return 0;
    return _base(s, states) * (1 - tollShare(s.ownerId!, s, states));
  }

  Future<void> setGate({
    required String gameId,
    required String uid,
    required String gateId,
    required bool closed,
    required Map<String, int> taxes,
  }) =>
      _province(gameId, gateId).update({
        'building.by': uid,
        'building.closed': closed,
        'building.taxes': taxes,
      });

  static bool isLinked(ProvinceState port, Map<String, ProvinceState> states) =>
      port.portTo != null && _mutual(port, states);

  /// Points [portId] at [targetId]. The link starts once the other side does
  /// the same from their port.
  Future<void> connect({
    required String gameId,
    required String uid,
    required String portId,
    required String targetId,
  }) =>
      _db.runTransaction<void>((tx) async {
        final mine = await tx.get(_province(gameId, portId));
        final target = await tx.get(_province(gameId, targetId));
        final ready = mine.data()?['portReadyAt'] as Timestamp?;
        if (ready != null && ready.toDate().isAfter(ServerClock.now())) {
          throw StateError('cooldown');
        }
        final theirs = target.data()?['building'];
        if (theirs is! Map || theirs['type'] != 'port') {
          throw StateError('gone');
        }
        final other = theirs['portTo'] as String?;
        if (other != null && other != portId) {
          final third = await tx.get(_province(gameId, other));
          final b = third.data()?['building'];
          if (b is Map && b['portTo'] == targetId) throw StateError('taken');
        }
        tx.update(mine.reference,
            {'building.portTo': targetId, 'building.portBy': uid});
      });

  /// Withdraws a connection that the other side has not answered.
  Future<void> cancel({required String gameId, required String portId}) =>
      _province(gameId, portId).update({
        'building.portTo': FieldValue.delete(),
        'building.portBy': FieldValue.delete(),
      });

  /// Breaks a live link: both ports start the cooldown and stop earning.
  Future<void> disconnect({
    required String gameId,
    required String uid,
    required String portId,
    required String otherId,
    required String otherUid,
  }) async {
    final update = {
      'building.portTo': FieldValue.delete(),
      'building.portBy': FieldValue.delete(),
      'portReadyAt':
          Timestamp.fromDate(ServerClock.now().add(GameRules.portCooldown)),
    };
    final batch = _db.batch()
      ..update(_province(gameId, portId), update)
      ..update(_province(gameId, otherId), update);
    await batch.commit();
    await syncIncome(gameId: gameId, uid: uid, portId: portId, income: 0);
    await syncIncome(
        gameId: gameId, uid: otherUid, portId: otherId, income: 0);
  }

  /// Stores a port's new income and updates the owner's gold rate.
  Future<void> syncIncome({
    required String gameId,
    required String uid,
    required String portId,
    required double income,
    String type = 'port',
  }) {
    final field = type == 'port' ? 'portIncome' : 'chokeIncome';
    final provinceRef = _province(gameId, portId);
    final playerRef =
        _db.collection('games').doc(gameId).collection('players').doc(uid);
    return _db.runTransaction<void>((tx) async {
      final province = await tx.get(provinceRef);
      final player = await tx.get(playerRef);
      final building = province.data()?['building'];
      if (province.data()?['ownerId'] != uid ||
          building is! Map ||
          building['type'] != type ||
          !player.exists) {
        return;
      }
      final delta = income - ((building[field] as num?)?.toDouble() ?? 0);
      if (delta.abs() < 1e-9) return;
      final data = player.data()!;
      final total = math.max(
          0.0, ((data['buildingIncome'] as num?)?.toDouble() ?? 0) + delta);
      tx.update(provinceRef, {'building.$field': income});
      tx.update(playerRef, {
        'gold': PlayerState.fromDoc(player).goldAt(ServerClock.now()),
        'goldUpdatedAt': FieldValue.serverTimestamp(),
        'buildingIncome': total,
        'goldRate': GameRules.incomeRate(
          territories: (data['ownedCount'] as num?)?.toInt() ?? 0,
          buildingIncome: total,
        ),
      });
    });
  }
}

/// The numbers behind one link, all in gold per hour.
class TradeReport {
  final Map<String, double> mine;
  final Map<String, double> theirs;

  /// What each side produces beyond the other, summed over resource types.
  final double exports, imports;

  /// Number of resource types that move either way.
  final int variety;

  const TradeReport._(
      this.mine, this.theirs, this.exports, this.imports, this.variety);

  factory TradeReport.of(
      String me, String other, Map<String, ProvinceState> states) {
    final a = PortService.production(me, states);
    final b = PortService.production(other, states);
    var out = 0.0, into = 0.0;
    var variety = 0;
    for (final k in {...a.keys, ...b.keys}) {
      final gap = (a[k] ?? 0) - (b[k] ?? 0);
      if (gap.abs() < 1e-9) continue;
      variety++;
      if (gap > 0) {
        out += gap;
      } else {
        into -= gap;
      }
    }
    return TradeReport._(a, b, out, into, variety);
  }

  /// Trade has to go both ways, so a one-sided surplus earns little.
  double get volume => math.sqrt(exports * imports);

  double get bonus => math.min(GameRules.portVarietyMax,
      GameRules.portVarietyStep * math.max(0, variety - 1));

  double get profit => math.min(GameRules.portMaxGoldPerSec * 3600,
      volume * GameRules.portTradeShare * (1 + bonus));
}
