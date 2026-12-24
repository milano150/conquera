/// Raise this by 1 with every release you publish.
///
/// Firestore `config/app` holds `minBuild` (number) and `updateUrl` (string).
/// Phones with a lower [kAppBuild] than `minBuild` are asked to update.
const int kAppBuild = 1;
