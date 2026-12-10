#!/usr/bin/env bash
# Run the Pascal consumer contract and paired native continuations. A backend
# and its model directory must match. ROUNDS defaults to five crossover pairs.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
args=(-Mdelphiunicode -FcUTF8 -CF64 -O2 "-FE$out" "-FU$out")
for unit in common engine host; do args+=("-Fu$root/macos/src/$unit"); done
fpc "${args[@]}" "$here/tab_contract.lpr" >"$out/build.log" || { tail -25 "$out/build.log"; exit 1; }
"$out/tab_contract"
fpc "${args[@]}" "$here/tab_threshold.lpr" >"$out/build.log" || { tail -25 "$out/build.log"; exit 1; }
"$out/tab_threshold" "${1:?runtime library}" "${2:?model directory}" "$here/tab_requests.tsv" "${3:-5}"
