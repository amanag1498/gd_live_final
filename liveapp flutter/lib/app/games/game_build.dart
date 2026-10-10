// Fail closed: games are compiled only by an explicit Android game build.
// A compile-time constant lets release AOT remove unreachable game code.
const bool gamesInBinary = bool.fromEnvironment(
  'GD_LIVE_INCLUDE_GAMES',
  defaultValue: false,
);
