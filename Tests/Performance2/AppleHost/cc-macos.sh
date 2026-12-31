#!/bin/sh
# measure.py takes CC as ONE executable, not a shell command. Use the same
# native compiler and explicit macOS SDK for the probe and both clean trees.
set -eu
exec "${FEATHER_MACOS_CLANG:?missing macOS clang}" -arch arm64 \
    -isysroot "${SDKROOT:?missing macOS SDK}" "$@"
