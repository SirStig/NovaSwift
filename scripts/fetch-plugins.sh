#!/usr/bin/env bash
# Fetch free community plug-ins into data/plugins/ (parser fixtures), via GitHub's LFS media endpoint.
# Redistributing one in a shipped app needs the author's permission.
set -euo pipefail
cd "$(dirname "$0")/.."
DEST="data/plugins"
mkdir -p "$DEST"

BASE="https://media.githubusercontent.com/media/andrews05/evstuff/master/plugins"

PLUGINS=(
  "The_Frozen_Heart.zip"          # Martin Turner — classic adventure TC
  "Femme_Fatale.zip"              # Martin Turner — sequel TC
  "Polycon_EV.zip"                # AnubisTTP — full total conversion
  "EV_Override_for_Nova.zip"      # EV Override ported onto the Nova engine
  "EV_Classic_for_Nova.zip"       # EV Classic ported onto the Nova engine
  "rEV_1.1.zip"                   # remastered EV Classic scenario
  "Cold_Fusion_for_Nova_1.0.1.zip"
  "Shields.zip"
  "Collision_Damage.zip"
  "Dodge_That.zip"
  "EVO_Extras.zip"
  "EVO_Facelift_1.0.7.zip"
)

fetch() { # filename
  local f="$1" out="$DEST/$1"
  if [ -f "$out" ]; then echo "✓ $f already downloaded"; return; fi
  echo "→ $f"
  if ! curl -fSL --retry 2 --max-time 300 -o "$out" "$BASE/$f"; then
    echo "  ✗ failed: $f (skipping)"; rm -f "$out"; return
  fi
  # A misconfigured LFS gives a tiny pointer file.
  if [ "$(wc -c < "$out")" -lt 1000 ]; then
    echo "  ✗ $f looks like an LFS pointer, not the real file — removing"; rm -f "$out"; return
  fi
  ( cd "$DEST" && unzip -oq "$f" ) && echo "  ✓ unzipped"
}

for p in "${PLUGINS[@]}"; do fetch "$p"; done

EV_DL="https://download.escape-velocity.games"
fetch_url() { # url  filename  subfolder
  local url="$1" f="$2" sub="$3" out="$DEST/$2"
  if [ -d "$DEST/$sub" ]; then echo "✓ $sub already installed"; return; fi
  echo "→ $f"
  if ! curl -fSL --retry 2 --max-time 600 -o "$out" "$url"; then
    echo "  ✗ failed: $f (skipping)"; rm -f "$out"; return
  fi
  mkdir -p "$DEST/$sub"
  ( cd "$DEST/$sub" && unzip -oq "../$f" ) && echo "  ✓ unzipped into $sub/"
}

fetch_url "$EV_DL/ARPIA2.zip" "ARPIA2.zip" "ARPIA2"

echo
echo "Downloaded plug-ins into $DEST/ (git-ignored)."
echo "Inspect one:  .build/debug/novaswift-extract types \"$DEST/The Frozen Heart/Nova Files/E3 Data.rez\""
