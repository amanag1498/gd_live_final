# GD Live iOS release without games

Android builds include Teen Patti, Greedy, Lucky 7, and Fortune Wheel by
default. Use `tool/build_android_games.sh` for a checked Play Store bundle.
For an App Store iOS release, build through `tool/build_ios_no_games.sh` so
`GD_LIVE_INCLUDE_GAMES=false` is compiled into the AOT executable. Game assets
are declared for Android only in `pubspec.yaml`. A direct iOS build without
that flag will include game code and must not be submitted.

The script runs `tool/verify_ios_no_games.py` on the produced IPA. Do not upload
an IPA if that check fails. Also inspect the release on a device or TestFlight:
the home wheel prompt and live-room games control must be absent, while live
rooms, calls, gifts, and wallet purchases continue to work.

After a signed IPA passes, upload the new build and tell App Review: "This iOS
build removes the card and dice betting games and prize wheel, including their
code and assets. They are not available in the iOS app. The app description
continues to describe only the features present in this iOS build." Select the
new build for the rejected version before resubmitting. Build 73 still contains
the old game content and must not be resubmitted.

The server denies iOS game APIs, including public game snapshots, and returns
disabled iOS game flags. A later iOS game release must deliberately change the
build setting, add iOS to the game asset declarations, remove the server guard,
verify the resulting IPA, update store metadata, and complete legal/App Review
assessment first.
