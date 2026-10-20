// Games are included by default for Android builds. iOS release builds pass
// GD_LIVE_INCLUDE_GAMES=false so AOT removes unreachable game code.
const bool gamesInBinary = bool.fromEnvironment(
  'GD_LIVE_INCLUDE_GAMES',
  defaultValue: true,
);
