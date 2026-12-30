#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cc -std=c11 -Wall -Wextra -Werror -IFeather/Utilities/ArchiveIO Tests/Memory/limits.c -o "$work/limits"
"$work/limits"
python3 -B Tests/Memory/test_profiles.py
