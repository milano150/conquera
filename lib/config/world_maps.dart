import '../services/firestore_service.dart';

/// Which map a world is played on. A world document with `map: 'v2'` uses
/// the new map; worlds without the field stay on the original one.
class WorldMaps {
  const WorldMaps._();

  static const String v1 = 'assets/maps/world.svg';
  static const String v2 = 'assets/maps/world_v2.svg';

  static Future<String> assetForGame(String gameId) async {
    final world = await FirestoreService()
        .watchWorldDoc(gameId: gameId)
        .first
        .timeout(const Duration(seconds: 8));
    return world?['map'] == 'v2' ? v2 : v1;
  }

  /// The country a territory id belongs to: 'US-TEXAS' -> 'US'.
  static String countryOf(String id) => id.split('-').first;
}
