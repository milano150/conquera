import 'resources_v2.dart';
import 'world_maps.dart';

/// What kind of place each territory is. Decides which buildings a province
/// may build (see [GameRules.buildingsFor]). Ids are the same ISO 3166-1
/// alpha-2 ids the SVG uses (the Caribbean Netherlands are BQBO, BQSA, BQSE).
///
/// Anything that is not landlocked counts as coastal, so the harbor is open
/// to every territory except the ones in [landlocked]. Island archipelagos
/// are coastal too.
class TerritoryTypes {
  TerritoryTypes._();

  /// No coast on the open ocean. (Kazakhstan, Turkmenistan and Azerbaijan
  /// only touch the Caspian, which is a lake, so they count as landlocked.)
  static const Set<String> landlocked = {
    // Europe
    'AD', 'LI', 'SM', 'VA',
    'AT', 'BY', 'CH', 'CZ', 'HU', 'LU', 'MD', 'MK', 'RS', 'SK', 'XK',
    // Caucasus & Central Asia
    'AM', 'AZ', 'KZ', 'KG', 'TJ', 'TM', 'UZ',
    // Asia
    'AF', 'BT', 'LA', 'MN', 'NP',
    // Africa
    'BF', 'BI', 'BW', 'CF', 'ET', 'LS', 'ML', 'MW', 'NE', 'RW', 'SS', 'SZ',
    'TD', 'UG', 'ZM', 'ZW',
    // South America
    'BO', 'PY',
  };

  /// Small islands and island groups. Only these may build an offshore rig.
  static const Set<String> islandArchipelagos = {
    // Caribbean
    'AG', 'AI', 'AW', 'BB', 'BL', 'BM', 'BQBO', 'BQSA', 'BQSE', 'BS', 'CW',
    'DM', 'GD', 'GP', 'JM', 'KN', 'KY', 'LC', 'MF', 'MQ', 'MS', 'PR', 'SX',
    'TC', 'TT', 'VC', 'VG', 'VI',
    // Atlantic
    'CV', 'FK', 'FO', 'ST',
    // Indian Ocean & Gulf
    'BH', 'KM', 'MU', 'MV', 'RE', 'SC', 'YT',
    // Pacific
    'AS', 'FJ', 'FM', 'GU', 'MH', 'MP', 'NC', 'NR', 'PF', 'PW', 'SB', 'TO',
    'TV', 'VU', 'WS',
    // Mediterranean
    'CY', 'MT',
    // Big island nations and archipelagos. Delete this block if you want
    // rigs for the small ones only.
    'CU', 'GB', 'GL', 'ID', 'IE', 'IS', 'JP', 'LK', 'MG', 'NZ', 'PG', 'PH',
    'TW',
  };

  /// Islands smaller than Sri Lanka (65,610 km²). Only these may build an
  /// island resort. Matched by exact id, so a mainland region never inherits
  /// this from its country.
  static const Set<String> smallIslands = {
    // Whole territories
    'AG', 'AI', 'AS', 'AW', 'AX', 'BB', 'BH', 'BL', 'BM', 'BQBO', 'BQSA',
    'BQSE', 'BS', 'BV', 'CK', 'CV', 'CW', 'CX', 'CY', 'DM', 'FJ', 'FK', 'FM',
    'FO', 'GD', 'GG', 'GP', 'GS', 'GU', 'HM', 'IM', 'IO', 'JE', 'JM', 'KI',
    'KM', 'KN', 'KY', 'LC', 'MF', 'MH', 'MP', 'MQ', 'MS', 'MT', 'MU', 'MV',
    'NC', 'NF', 'NR', 'NU', 'PF', 'PM', 'PN', 'PR', 'PW', 'RE', 'SB', 'SC',
    'SG', 'SH', 'ST', 'SX', 'TC', 'TF', 'TO', 'TT', 'TV', 'TW', 'VC', 'VG',
    'VI', 'VU', 'WF', 'WS', 'YT',
    // Island regions of larger countries (v2 map)
    'CA-PRINCEEDWARDISLAND', 'CN-HAINAN', 'EC-GALAPAGOS', 'ES-CANARYISLANDS',
    'ID-BALI', 'ID-BANGKABELITUNGISLANDS', 'ID-EASTNUSATENGGARA', 'ID-MALUKU',
    'ID-NORTHMALUKU', 'ID-RIAUISLANDS', 'ID-WESTNUSATENGGARA',
    'IN-ANDAMANANDNICOBARISLANDS', 'IN-LAKSHADWEEP', 'JP-KYUSHU',
    'JP-OKINAWA', 'JP-SHIKOKU', 'NO-JANMAYEN', 'NO-SVALBARD', 'PT-AZORES',
    'PT-MADEIRA', 'US-HAWAII',
  };

  static bool isSmallIsland(String provinceId) =>
      smallIslands.contains(provinceId);

  /// High altitude territories: famous mountain outposts around the world, plus
  /// the regions with very high terrain. Only these may build a high altitude radar. Matched by
  /// exact id, so other regions of the same country don't get it. Edit freely.
  static const Set<String> mountainous = {
    'US-ALASKA', // Denali
    'CA-BRITISHCOLUMBIA', // Canadian Rockies
    'US-COLORADO', // Colorado Rockies
    'US-HAWAII', // Mauna Kea
    'MX-PUEBLA', // Popocatépetl
    'PE', // Peruvian Andes
    'AR-MENDOZA', // Aconcagua
    'IS-SOUTHERN', // Icelandic glaciers
    'NO-WEST', // Norwegian fjords
    'CH', // Swiss Alps
    'GE', // Caucasus
    'MA', // Atlas Mountains
    'ET', // Ethiopian Highlands
    'TZ', // Kilimanjaro
    'LS', // Drakensberg
    'YE', // Yemeni Highlands
    'KG', // Tian Shan
    'NP', // Everest
    'JP-CHUBU', // Mount Fuji and Japanese Alps
    'RU-KAMCHATKA', // Kamchatka volcanoes
    'ID-PAPUA', // Puncak Jaya
    'NZ', // Southern Alps
    // The same outposts on the v1 map, where these countries are not split.
    'AR', 'CA', 'ID', 'IS', 'JP', 'MX', 'NO', 'RU', 'US',
    // Very high terrain: Himalaya, Tibet, Andes, Iranian and Mexican plateaus...
    'AD', 'AF', 'AM', 'AR-CATAMARCA', 'AR-JUJUY', 'AR-SALTA', 'AR-SANJUAN',
    'AT', 'BI', 'BO', 'BT', 'CL', 'CN-GANSU', 'CN-NINGXIA', 'CN-QINGHAI',
    'CN-SICHUAN', 'CN-TIBET', 'CN-XINJIANG', 'CN-YUNNAN',
    'IN-ARUNACHALPRADESH', 'IN-HIMACHALPRADESH', 'IN-JAMMUANDKASHMIR',
    'IN-LADAKH', 'IN-SIKKIM', 'IN-UTTARAKHAND', 'IR-ALBORZ',
    'IR-CHAHARMAHALANDBAKHTIARI', 'IR-EASTAZERBAIJAN', 'IR-FARS',
    'IR-HAMADAN', 'IR-ISFAHAN', 'IR-KOHGILUYEHANDBOYERAHMAD', 'IR-KURDISTAN',
    'IR-LORESTAN', 'IR-MARKAZI', 'IR-QAZVIN', 'IR-TEHRAN',
    'IR-WESTAZERBAIJAN', 'IR-ZANJAN', 'MN', 'MX-AGUASCALIENTES',
    'MX-CHIHUAHUA', 'MX-DURANGO', 'MX-GUANAJUATO', 'MX-HIDALGO', 'MX-MEXICO',
    'MX-MORELOS', 'MX-QUERETARO', 'MX-STATEOFMEXICO', 'MX-TLAXCALA',
    'MX-ZACATECAS', 'PK-KHYBERANDGILGIT', 'RU-ALTAIREPUBLIC',
    'RU-KARACHAYCHERKESSREPUBLIC', 'RU-TUVAREPUBLIC', 'RW', 'TJ',
    'TR-EASTERNANATOLIA', 'US-IDAHO', 'US-NEVADA', 'US-NEWMEXICO', 'US-UTAH',
    'US-WYOMING',
    // v1 map countries for the above.
    'CN', 'IN', 'IR', 'PK', 'TR',
  };

  static bool isMountainous(String provinceId) =>
      mountainous.contains(provinceId);

  static bool isLandlocked(String provinceId) =>
      landlocked.contains(provinceId) ||
      inlandRegionsV2.contains(provinceId) ||
      landlocked.contains(WorldMaps.countryOf(provinceId));

  static bool isCoastal(String provinceId) => !isLandlocked(provinceId);

  static bool isIslandArchipelago(String provinceId) =>
      islandArchipelagos.contains(provinceId) ||
      islandArchipelagos.contains(WorldMaps.countryOf(provinceId));
}