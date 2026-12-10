#!/usr/bin/env bash
# Exercise cancellation against both real backends, then run two real clients
# against an isolated production helper. Build the dictionaries and models first.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
arch="${CASSOTIS_ARCH:-$(uname -m)}"
bin="$root/build/$arch/bin"
native="$root/src/host/native"
models="${CASSOTIS_MODEL_DIRECTORY:-$root/build/$arch/Cassotis.app/Contents/Resources/models}"
dict="$root/build/dictionaries"
ort="$root/third_party/onnxruntime/osx-$arch"
out="$(mktemp -d /private/tmp/cassotis-lm-tests.XXXXXX)"
cleanup() {
    if [[ -n "${helper:-}" ]]; then
        kill "$helper" 2>/dev/null || true
        wait "$helper" 2>/dev/null || true
    fi
    rm -rf "$out"
}
trap cleanup EXIT
mkdir -p "$out/units" "$out/data"
flags=(-arch "$arch" -mmacosx-version-min=14.0 -std=c++20 -O2 -Wall -Wextra -Werror -ffp-contract=off)
xcrun clang++ "${flags[@]}" "$root/../ios/bench/lm/cancel_test.cpp" -o "$out/cancel_test"
xcrun clang++ "${flags[@]}" -dynamiclib -fobjc-arc -fmodules -fcxx-modules -DCASSOTIS_LM_TEST_BARRIERS \
    "$native/nc_char_lm_coreml.mm" -o "$out/libcassotis_coreml.dylib"
ln -s "$ort/libonnxruntime.1.20.1.dylib" "$out/libonnxruntime.1.20.1.dylib"
xcrun clang++ "${flags[@]}" -dynamiclib -pthread -DCASSOTIS_LM_TEST_BARRIERS \
    -I"$root/third_party/onnxruntime/include" "$native/nc_char_lm_ort.cpp" "$root/build/$arch/trie_attention.o" \
    "$ort/libonnxruntime.1.20.1.dylib" -Wl,-rpath,@loader_path -o "$out/libcassotis_ort.dylib"
"$out/cancel_test" "$out/libcassotis_coreml.dylib" "$models/char_lm" coreml
"$out/cancel_test" "$out/libcassotis_ort.dylib" "$root/data/models/char_lm" ort

export CASSOTIS_MODEL_DIRECTORY="$models" CASSOTIS_DATA_DIRECTORY="$out/data" CASSOTIS_CHAR_LM_PROFILE=1
args=(-Mdelphiunicode -FcUTF8 -CF64 -O2 -Si "-FE$out" "-FU$out/units")
for unit in common engine dictionary ipc service host; do args+=("-Fu$root/src/$unit"); done
for test in lm_mailbox_test lm_poll_ticket_test; do
    fpc "${args[@]}" "$root/tools/bench/$test.lpr" >"$out/build.log" || { tail -25 "$out/build.log"; exit 1; }
done
"$out/lm_mailbox_test"
"$out/lm_poll_ticket_test" "$dict/dict_sc.db" "$dict/dict_tc.db"

for test in socket_replay multi_context polyphone_replay; do
    xcrun clang++ "${flags[@]}" "$root/tools/bench/$test.cpp" "$root/src/macos/EngineClient.cpp" -o "$out/$test"
done
"$bin/cassotis-engine" --serve --socket "$out/s" --parent-pid "$$" --dictionary "$dict/dict_sc.db" \
    --dictionary-traditional "$dict/dict_tc.db" --user-dictionary '' >"$out/helper.log" 2>&1 &
helper=$!
for ((i=0; i<1800; i++)); do [[ -S "$out/s" ]] && break; sleep .05; done
"$out/socket_replay" --socket "$out/s" --corpus "$root/../ios/bench/corpus.tsv" --keys 1 --pace-us 0 >/dev/null
for ((i=0; i<1800; i++)); do
    if grep -q 'char-lm ready; runtime=coreml' "$out/helper.log" && grep -q 'lm-repair ready;.*runtime=coreml' "$out/helper.log"; then break; fi
    sleep .05
done
[[ "$i" -lt 1800 ]] || { tail -20 "$out/helper.log"; exit 1; }
"$out/multi_context" "$out/s"
"$out/polyphone_replay" "$out/s"
