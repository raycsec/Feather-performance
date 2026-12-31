#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
cross=$(mktemp -d "$PWD/.feather-external-cross.XXXXXX")
trap 'rm -rf "$tmp" "$cross"' EXIT
cc -std=c11 -Wall -Wextra -Werror -O2 -IFeather/Utilities/ExternalAppTree \
   Feather/Utilities/ExternalAppTree/FeatherExternalAppTree.c Tests/ExternalAppTree/main.c -o "$tmp/tree"
"$tmp/tree" "$cross"

if [[ $(uname -s) == Linux ]]; then
    python3 -B Tests/VirtualOTA/verify_range_cost.py --regress-only
fi

python3 -B Tests/PortablePath/test_keys.py
