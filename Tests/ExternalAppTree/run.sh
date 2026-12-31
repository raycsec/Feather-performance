#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cc -std=c11 -Wall -Wextra -Werror -O2 -IFeather/Utilities/ExternalAppTree \
   Feather/Utilities/ExternalAppTree/FeatherExternalAppTree.c Tests/ExternalAppTree/main.c -o "$tmp/tree"
"$tmp/tree"
