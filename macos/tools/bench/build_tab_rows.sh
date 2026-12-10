#!/usr/bin/env bash
# Link the phone host's probe to a specific macOS Core ML build for paired runs.
set -euo pipefail
root="$(cd "$(dirname "$0")/../../.." && pwd -P)"
libdir="$(cd "${1:?usage: build_tab_rows.sh LIB_DIRECTORY OUTPUT}" && pwd -P)"
out="${2:?missing output executable}"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -I"$root/ios/client" -I"$root/macos/src/embed" \
    "$root/ios/bench/lm/tab_rows_main.mm" "$root/ios/bench/lm/TabRowsProbe.mm" \
    "$root/ios/bench/replay.cpp" "$libdir/libcassotis_coreml.dylib" \
    -framework Foundation -Wl,-dead_strip -Xlinker -rpath -Xlinker "$libdir" -o "$out"
