import 'package:cloud_firestore/cloud_firestore.dart';

import '../config/game_rules.dart';

/// The fleet of a naval base (the `fleet` field of its province document).
class Fleet {
  final String ownerId;
  final String targetId;
  final DateTime departAt;
  final DateTime arriveAt;

  /// Set once the fleet is called home: when it docks again.
  final DateTime? returnAt;

  const Fleet({
    required this.ownerId,
    required this.targetId,
    required this.departAt,
    required this.arriveAt,
    this.returnAt,
  });

  static Fleet? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final owner = raw['owner'], target = raw['targetId'];
    final depart = raw['departAt'], arrive = raw['arriveAt'];
    final back = raw['returnAt'];
    if (owner is! String || target is! String) return null;
    if (depart is! Timestamp || arrive is! Timestamp) return null;
    return Fleet(
      ownerId: owner,
      targetId: target,
      departAt: depart.toDate(),
      arriveAt: arrive.toDate(),
      returnAt: back is Timestamp ? back.toDate() : null,
    );
  }

  Duration get travelTime => arriveAt.difference(departAt);

  /// Where the ship is on its route: 0 = home, 1 = off the target. A fleet
  /// called back early turns around where it was.
  double progress(DateTime now) {
    final total = travelTime.inMilliseconds;
    if (total <= 0) return returnAt == null ? 1 : 0;
    double share(Duration d) => (d.inMilliseconds / total).clamp(0.0, 1.0);
    final back = returnAt;
    if (back == null) return share(now.difference(departAt));
    // Called back early, the trip home equals the trip out, so the turn was
    // halfway between leaving and docking. Otherwise it took a full trip.
    final whole = back.difference(departAt);
    final turnedAt = whole < travelTime * 2
        ? departAt.add(whole ~/ 2)
        : back.subtract(travelTime);
    return (share(turnedAt.difference(departAt)) -
            share(now.difference(turnedAt)))
        .clamp(0.0, 1.0);
  }
  bool isReturning() => returnAt != null;
  bool isDocked(DateTime now) => returnAt != null && !now.isBefore(returnAt!);
  bool isStationed(DateTime now) =>
      returnAt == null && !now.isBefore(arriveAt);
}

/// A province's document under games/{gameId}/provinces/{provinceId}.
/// The document id is the SVG province id ("US", "FR", ...). A province
/// with no document is neutral.
class ProvinceState {
  final String id;
  final String? ownerId;

  /// Idle-style snapshot, like gold: the current value will be derived
  /// from this plus [troopsUpdatedAt] once troops regenerate.
  final double troops;
  final DateTime? troopsUpdatedAt;

  final String buildingType;
  final int buildingLevel;

  /// When the building was last used (a missile silo's last launch).
  final DateTime? buildingLastUsedAt;

  /// Navy power held here; only meaningful while the building is a naval base.
  final double navy;

  final Fleet? fleet;

  /// The port this port asked to trade with.
  final String? portTo;

  /// Until then this territory's port can't link (set on disconnecting).
  final DateTime? portReadyAt;

  /// Chokepoint settings: tax percent per link, and whether it is shut.
  final Map<String, int> taxes;
  final bool gateClosed;

  /// Partners of a market or refinery here.
  final int trades;

  /// An insurgent built this: it earns nothing for anyone else.
  final bool insurgentBuilt;

  /// Gold per second from a port's trade link or a chokepoint's tolls.
  final double tradeIncome;

  /// Spy networker: where its spy is (or is heading), when it arrives, and
  /// whether it was caught.
  final String? spyTo;
  final DateTime? spyArriveAt;
  final bool spyCaught;

  /// Until then this territory's spy networker can't send a spy.
  final DateTime? spyReadyAt;

  /// Which way a directional radar here looks (see GameRules.directionNames).
  /// Null = not aimed yet.
  final int? direction;

  /// Until then this territory's directional radar can't be turned.
  final DateTime? turnReadyAt;

  const ProvinceState({
    this.insurgentBuilt = false,
    required this.id,
    required this.ownerId,
    required this.troops,
    required this.troopsUpdatedAt,
    required this.buildingType,
    required this.buildingLevel,
    this.buildingLastUsedAt,
    this.navy = 0,
    this.fleet,
    this.portTo,
    this.portReadyAt,
    this.spyTo,
    this.spyArriveAt,
    this.spyCaught = false,
    this.spyReadyAt,
    this.direction,
    this.turnReadyAt,
    this.trades = 0,
    this.taxes = const {},
    this.gateClosed = false,
    this.tradeIncome = 0,
  });

  factory ProvinceState.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data() ?? const <String, dynamic>{};
    final building = data['building'];
    // Mines were removed from the game: old ones count as empty land.
    final type = building is Map && building['type'] != 'mines'
        ? building['type'] as String?
        : null;
    // Settings left by a previous owner are ignored.
    final gate = type == 'chokepoint' &&
            (building as Map)['by'] == data['ownerId']
        ? building
        : const {};
    // A spy sent by a previous owner is ignored.
    final spy = type == GameRules.spyNetworker.id &&
            (building as Map)['spyBy'] == data['ownerId']
        ? building
        : const {};
    final updated = data['troopsUpdatedAt'];
    final lastUsed = building is Map ? building['lastUsedAt'] : null;
    return ProvinceState(
      insurgentBuilt: building is Map && building['insurgent'] == true,
      id: doc.id,
      ownerId: data['ownerId'] as String?,
      troops: (data['troops'] as num?)?.toDouble() ?? 0,
      troopsUpdatedAt: updated is Timestamp ? updated.toDate() : null,
      buildingType: type ?? 'none',
      buildingLevel: building is Map && type != null
          ? (building['level'] as num?)?.toInt() ?? 0
          : 0,
      buildingLastUsedAt: lastUsed is Timestamp ? lastUsed.toDate() : null,
      navy: (data['navy'] as num?)?.toDouble() ?? 0,
      fleet: Fleet.fromMap(data['fleet']),
      // A request left by a previous owner is ignored.
      portTo: type == 'port' && building['portBy'] == data['ownerId']
          ? building['portTo'] as String?
          : null,
      taxes: {
        for (final e in ((gate['taxes'] as Map?) ?? const {}).entries)
          e.key as String: (e.value as num).toInt(),
      },
      gateClosed: gate['closed'] == true,
      tradeIncome: building is Map && (type == 'port' || type == 'chokepoint')
          ? (building[type == 'port' ? 'portIncome' : 'chokeIncome'] as num?)
                  ?.toDouble() ??
              0
          : 0,
      portReadyAt: (data['portReadyAt'] as Timestamp?)?.toDate(),
      direction: type == GameRules.directionalRadar.id
          ? ((building as Map)['dir'] as num?)?.toInt()
          : null,
      turnReadyAt: data['dirReadyBy'] == data['ownerId']
          ? (data['dirReadyAt'] as Timestamp?)?.toDate()
          : null,
      spyTo: spy['spyTo'] as String?,
      spyArriveAt: (spy['spyArriveAt'] as Timestamp?)?.toDate(),
      spyCaught: spy['spyCaught'] == true,
      spyReadyAt: data['spyReadyBy'] == data['ownerId']
          ? (data['spyReadyAt'] as Timestamp?)?.toDate()
          : null,
      trades: building is Map ? (building['trades'] as num?)?.toInt() ?? 0 : 0,
    );
  }

  /// When a missile silo here can fire again (null = ready).
  DateTime? get missileReadyAt =>
      buildingLastUsedAt?.add(GameRules.missileCooldown);

  /// The fleet that is away from this base (null = docked). A fleet left
  /// over from a previous owner or building is ignored.
  Fleet? awayFleet(DateTime now) {
    final f = fleet;
    if (f == null || !isNavalBase || f.ownerId != ownerId) return null;
    return f.isDocked(now) ? null : f;
  }

  /// True for a naval base (it shows power/navy on the map).
  bool get isNavalBase => GameRules.navalRadiusOf(buildingType) > 0;

  bool get hasBuilding => buildingType != 'none' && buildingType.isNotEmpty;

  /// Text for the info panel and the province window. The level is stored
  /// but not shown for now.
  String get buildingLabel {
    if (!hasBuilding) return 'None';
    return GameRules.buildingById(buildingType)?.name ??
        _prettify(buildingType);
  }

  static String _prettify(String raw) {
    final spaced = raw.replaceAll('_', ' ');
    return spaced[0].toUpperCase() + spaced.substring(1);
  }
}