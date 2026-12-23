/// A major shipping chokepoint. [sides] are groups of territory ids: a route
/// uses it when it comes within [reach] sea grid cells of every group (0 =
/// it cuts through the land, as in a canal). Its buildable territories are
/// all the ids listed.
class Chokepoint {
  final String name;
  final List<List<String>> sides;
  final int reach;

  const Chokepoint(this.name, this.sides, this.reach);

  bool has(String territoryId) => sides.any((s) => s.contains(territoryId));

  static const all = [
    Chokepoint('Suez Canal', [['EG']], 0),
    Chokepoint('Panama Canal', [['PA']], 0),
    Chokepoint('Bosphorus', [['TR-MARMARA']], 2),
    Chokepoint('Strait of Gibraltar', [['ES-SOUTH'], ['MA']], 4),
    Chokepoint('Dover Strait', [['GB-SOUTHENGLAND'], ['FR-NORTH']], 4),
    Chokepoint('Danish Straits', [['DK'], ['SE-SOUTH']], 5),
    Chokepoint('Strait of Hormuz', [['OM'], ['IR-HORMOZGAN']], 6),
    Chokepoint('Bab-el-Mandeb', [['DJ'], ['YE']], 5),
    Chokepoint('Strait of Malacca',
        [['MY', 'SG'], ['ID-NORTHSUMATRA', 'ID-RIAU', 'ID-ACEH']], 8),
    Chokepoint('Cape of Good Hope', [['ZA-WESTERNCAPE']], 14),
  ];

  static Chokepoint? at(String territoryId) {
    for (final c in all) {
      if (c.has(territoryId)) return c;
    }
    return null;
  }
}
