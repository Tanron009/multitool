#!/usr/bin/env bash
# Copies the Recipes backend (backend/src/*.js) into the app, so the app can put it on the person's own
# Cloudflare account (Settings > Set up my Worker for me). Run by build-ipa.sh before xcodegen.
# The copies are named worker-<name>.js.txt so Xcode bundles them as plain resources; the app strips that
# again when it uploads them. They are generated, never committed (see .gitignore).
set -euo pipefail
cd "$(dirname "$0")/.."
SRC=../backend/src
DEST=App/BackendSetup/Worker
[[ -f "$SRC/index.js" ]] || { echo "Can't find $SRC/index.js"; exit 1; }
rm -rf "$DEST"
mkdir -p "$DEST"
n=0
for f in "$SRC"/*.js; do
  cp "$f" "$DEST/worker-$(basename "$f").txt"
  n=$((n + 1))
done
echo "Copied $n backend files into $DEST"
