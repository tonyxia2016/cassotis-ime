#!/usr/bin/env bash
# The default bench uses a private helper and database. --system exercises the
# installed IMK input source in its current settings, using a throwaway text view.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
work="$(mktemp -d /private/tmp/cassotis-appkit.XXXXXX)"
engine="$root/build/${CASSOTIS_ARCH:-arm64}/bin/cassotis-engine"
cleanup() {
    if [[ -n "${helper:-}" ]]; then
        kill "$helper" 2>/dev/null || true
        wait "$helper" 2>/dev/null || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT
if [[ "${1:-}" == --system ]]; then
    bundle="$work/CassotisTextFixture.app"
    mkdir -p "$bundle/Contents/MacOS"
    cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>CassotisTextFixture</string>
  <key>CFBundleExecutable</key><string>TextFixture</string>
  <key>CFBundleIdentifier</key><string>test.cassotis.native.textfixture</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
    xcrun clang++ -std=c++20 -O2 -fobjc-arc -Wno-deprecated-declarations \
        -framework AppKit -framework Carbon -framework CoreGraphics -framework ApplicationServices \
        "$root/tools/bench/prediction_system_appkit.mm" -o "$bundle/Contents/MacOS/TextFixture"
    codesign --sign - "$bundle"
    "$bundle/Contents/MacOS/TextFixture"
    exit
fi
models="$work/no-model"
with_model=0
if [[ "${1:-}" == --model ]]; then
    shift
    models="${CASSOTIS_MODEL_DIRECTORY:-$root/build/${CASSOTIS_ARCH:-arm64}/Cassotis.app/Contents/Resources/models}"
    [[ -d "$models/char_lm/char_lm.mlmodelc" ]] || { echo "Missing compiled model in $models" >&2; exit 1; }
    with_model=1
fi
CASSOTIS_CHAR_LM_PROFILE="$with_model" CASSOTIS_DATA_DIRECTORY="$work" CASSOTIS_MODEL_DIRECTORY="$models" "$engine" --serve --socket "$work/engine.sock" \
    --dictionary "$root/build/dictionaries/dict_sc.db" --dictionary-traditional "$root/build/dictionaries/dict_tc.db" \
    --user-dictionary "$work/user.db" >"$work/helper.log" 2>&1 &
helper=$!
frontend="$root/src/macos"
if [[ "$with_model" == 1 ]]; then
    xcrun clang++ -std=c++20 -O2 "$root/tools/bench/socket_replay.cpp" "$frontend/EngineClient.cpp" -o "$work/warmup"
    "$work/warmup" --socket "$work/engine.sock" --corpus "$root/../ios/bench/corpus.tsv" --keys 1 --pace-us 0 >/dev/null
    for ((i=0; i<900; i++)); do
        if grep -q 'char-lm ready; runtime=coreml' "$work/helper.log" && grep -q 'lm-repair ready;.*runtime=coreml' "$work/helper.log"; then break; fi
        sleep 0.1
    done
    [[ "$i" -lt 900 ]] || { cat "$work/helper.log" >&2; exit 1; }
fi
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Wno-deprecated-declarations -I"$frontend" -I"$root/src/sync" \
    -framework AppKit -framework Carbon -framework InputMethodKit -framework UniformTypeIdentifiers \
    -framework QuartzCore -framework CloudKit -framework Security -lsqlite3 -lcompression \
    "$root/tools/bench/prediction_appkit.mm" "$frontend"/{InputSession,CandidatePanel,InputModePanel,CandidateAppearance}.mm \
    "$frontend"/{SettingsController,CustomPhraseEditor,ShortcutRecorder,RuntimeLog,SyncController}.mm \
    "$frontend/EngineClient.cpp" "$root/src/sync/CloudSync.mm" "$root/src/sync/SyncStore.cpp" -o "$work/appkit"
"$work/appkit" "$work/engine.sock" "${1:-1000}" "$with_model"
