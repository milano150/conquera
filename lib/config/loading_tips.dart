/// Tips shown under the loading circle. One is picked at random per load.
/// To add more, write a new line in quotes and end it with a comma.
const List<String> kLoadingTips = [
  // economy
  'each new income building of the same kind costs more, so mix them up',
  'only your first few territories are free to hold, upkeep climbs after that',
  'build a market where you own many of the bordering territories',
  'an oil refinery earns nothing without a bordering rig or oil field of yours',
  'for a port to earn, both players have to connect to each other',
  'ports earn more when each side produces what the other lacks',
  'a chokepoint can tax or block the trade routes passing through it',

  // expanding and attacking
  'claiming empty land does not start your attack cooldown',
  'claiming gets pricier as your empire grows',
  'sea links count as borders, so check across the water',
  'one power always stays behind, so you need at least 2 to attack or claim',
  'a failed attack costs each attacking territory 75% of its power',
  'barracks add their power to attacks from your bordering territories',
  'battalions give you the most power for your gold',

  // defence and gold
  'a fortress makes a territory 50% harder to invade',
  'a wall triples defence, but that territory can no longer attack or claim',
  'your gold is split across your territories, and annexing one takes its share',
  'a treasury keeps half your gold in one place, so guard it well',
  'a vault holds all your gold, lose it and you lose everything in it',

  // scouting and missiles
  'a watchtower shows the buildings and power of bordering territories',
  'high altitude radars see twice as far as normal radars',
  'missiles destroy buildings, but walls and fortresses survive them',
  'a dome shields its territory and your bordering ones from missiles',
  'a missile arsenal next to a silo makes each launch cheaper',
  'a range booster next to a silo adds 50% missile range',

  // navy
  'a fleet at a coast adds its power to any attack on it, even from land',
  'farther targets take your fleet longer to reach',
  'up to 2 shipyards can boost the range and capacity of a naval base',
];