#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

build_start="$(mktemp)"
trap 'rm -f "$build_start"' EXIT

# Use this entry point for App Store builds. The source default includes games,
# so the explicit false value is required to exclude them from the iOS binary.
flutter build ipa --release --dart-define=GD_LIVE_INCLUDE_GAMES=false "$@"

ipa="$(find build/ios/ipa -maxdepth 1 -name '*.ipa' -type f -newer "$build_start" -print -quit)"
if [[ -z "$ipa" ]]; then
  echo "No IPA was produced" >&2
  exit 1
fi
python3 tool/verify_ios_no_games.py "$ipa"
