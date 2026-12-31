#!/usr/bin/env bash
set -euo pipefail
[[ "$(uname -s)/$(uname -m)" == Darwin/arm64 ]] || { echo 'Requires a native Apple Silicon macOS runner' >&2; exit 77; }
[[ "${GITHUB_REPOSITORY:-}" == raycsec/Feather-performance && "${GITHUB_REF:-}" == refs/heads/work/performance-background ]] || exit 65
cd "$(dirname "$0")/../../.."
repo="$PWD"; candidate="$(git rev-parse HEAD)"; base='cfa3fc10336332c81ca4975099cb34dc234d1d0f'
[[ "$candidate" == "$GITHUB_SHA" && "$candidate" != "$base" ]]
deps=("$RUNNER_TEMP"/spm/checkouts/*/Zip/minizip)
[[ "${#deps[@]}" -eq 1 && -f "${deps[0]}/unzip.c" ]]
fork='https://github.com/raycsec/Feather-performance.git'
remote="$(git remote get-url origin)"
[[ "$remote" == "$fork" || "$remote" == "${fork%.git}" ]]
# Only the exact public baseline from this same fork; do not deepen/clone upstream.
if ! git cat-file -e "$base^{commit}" 2>/dev/null; then git fetch --no-tags --depth=1 "$fork" "$base"; fi
w="$(mktemp -d "$RUNNER_TEMP/feather-arm-paired.XXXXXX")"
cleanup() { git -C "$repo" worktree remove --force "$w/before" 2>/dev/null || :; git -C "$repo" worktree remove --force "$w/after" 2>/dev/null || :; rm -rf "$w"; }
trap cleanup EXIT
git worktree add --detach "$w/before" "$base"
git worktree add --detach "$w/after" "$candidate"
mkdir "$w/jobs"
FEATHER_MACOS_CLANG="$(xcrun --sdk macosx --find clang)"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
[[ -x "$FEATHER_MACOS_CLANG" && -d "$SDKROOT" ]] || { echo 'Missing selected macOS compiler or SDK' >&2; exit 1; }
CC="$repo/Tests/Performance2/AppleHost/cc-macos.sh"
export FEATHER_MACOS_CLANG SDKROOT CC
"$CC" -std=c11 -Wall -Wextra -Werror -O2 Tests/Performance2/AppleHost/crc_probe.c -lz -pthread -o "$w/crc"
"$w/crc" > "$w/strategy.json"
python3 -B Tests/Performance2/measure.py --baseline "$w/before" --candidate "$w/after" --minizip "${deps[0]}" --work "$w/jobs" --out "$w/native.json" --pairs 8 --groups 16 --workers 4
python3 -B Tests/Performance2/AppleHost/attest.py "$w/native.json" "$w/strategy.json" "$candidate" "$RUNNER_TEMP/Feather-apple-arm-paired.json"
