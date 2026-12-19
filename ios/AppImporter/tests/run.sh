#!/usr/bin/env bash
# Tests ios/AppImporter/RSAppTools.cpp on a normal computer.   Needs: g++, zlib headers (zlib1g-dev), python3.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
python3 "$HERE/make_fixtures.py" "$TMP/fx"
g++ -std=c++17 -O1 -Wall -Wextra -fsanitize=address,undefined -o "$TMP/test" "$HERE/test_apptools.cpp" "$HERE/../RSAppTools.cpp" -lz
mkdir -p "$TMP/work"
"$TMP/test" "$TMP/fx" "$TMP/work"
