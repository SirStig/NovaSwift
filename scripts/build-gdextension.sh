#!/usr/bin/env bash
# Build the NovaSwiftGodot GDExtension (the Swift ↔ Godot bridge) for the host
# platform and copy the resulting dynamic library into godot/bin/, where
# godot/NovaSwift.gdextension expects it.
#
# Requires a Swift toolchain (swift.org) on PATH. Works on Linux, macOS, and
# Windows (Git Bash / MSYS with the Swift toolchain). See godot/README.md.
#
#   scripts/build-gdextension.sh [release|debug]   (default: release)
#
# Release is the default: a Swift debug build runs the engine (AI, collision, the readbacks) an order of
# magnitude slower than release, which is what made flight feel laggy. Pass `debug` only to step through
# the bridge in a debugger. The macOS ad-hoc codesign and Linux $ORIGIN rpath below apply to both.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
BRIDGE_DIR="godot/bridge"
OUT_DIR="godot/bin"
mkdir -p "$OUT_DIR"

if ! command -v swift >/dev/null 2>&1; then
  echo "error: no 'swift' on PATH. Install the Swift toolchain from https://swift.org/download/" >&2
  exit 1
fi

# Skip interface verification: SwiftGodot's swiftinterface re-imports a private C module and fails on Linux.
SWIFT_FLAGS=(-Xswiftc -no-verify-emitted-module-interface)

# So the .so finds its siblings on a machine without Swift.
if [ "$(uname -s)" = "Linux" ]; then
  SWIFT_FLAGS+=(-Xlinker -rpath -Xlinker '$ORIGIN')
fi

# BUILD_SCRATCH keeps container builds out of the host's .build.
if [ -n "${BUILD_SCRATCH:-}" ]; then SWIFT_FLAGS+=(--scratch-path "$PWD/$BRIDGE_DIR/$BUILD_SCRATCH"); fi

echo "→ swift version:"; swift --version | sed 's/^/    /'
echo "→ building NovaSwiftGodot ($CONFIG) in $BRIDGE_DIR …"
swift build --package-path "$BRIDGE_DIR" -c "$CONFIG" "${SWIFT_FLAGS[@]}"

BIN_PATH="$(swift build --package-path "$BRIDGE_DIR" -c "$CONFIG" "${SWIFT_FLAGS[@]}" --show-bin-path)"

copied=0
for f in \
  "$BIN_PATH/libNovaSwiftGodot.so" \
  "$BIN_PATH/libNovaSwiftGodot.dylib" \
  "$BIN_PATH/NovaSwiftGodot.dll" \
  "$BIN_PATH/libNovaSwiftGodot.dll"; do
  if [ -f "$f" ]; then
    base="$(basename "$f")"
    # The .gdextension lists NovaSwiftGodot.dll.
    [ "$base" = "libNovaSwiftGodot.dll" ] && base="NovaSwiftGodot.dll"
    cp -f "$f" "$OUT_DIR/$base"
    echo "✓ copied $base → $OUT_DIR/"
    copied=1
  fi
done

if [ "$copied" -eq 0 ]; then
  echo "error: no NovaSwiftGodot dynamic library found in $BIN_PATH" >&2
  ls -la "$BIN_PATH" >&2 || true
  exit 1
fi

# SwiftGodot is dynamic too and must sit beside the bridge.
for f in \
  "$BIN_PATH/libSwiftGodot.so" \
  "$BIN_PATH/libSwiftGodot.dylib" \
  "$BIN_PATH/SwiftGodot.dll" \
  "$BIN_PATH/libSwiftGodot.dll"; do
  if [ -f "$f" ]; then
    base="$(basename "$f")"
    [ "$base" = "libSwiftGodot.dll" ] && base="SwiftGodot.dll"
    cp -f "$f" "$OUT_DIR/$base"
    echo "✓ copied $base → $OUT_DIR/"
  fi
done

# Overwriting a signed dylib leaves a stale signature and the kernel SIGKILLs Godot; re-sign ad hoc.
if [ "$(uname)" = "Darwin" ] && command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - "$OUT_DIR"/*.dylib
  echo "✓ ad-hoc signed $OUT_DIR/*.dylib"
fi

echo "Done. Open godot/ in Godot 4.2+ (or run the exported build) to play the slice."
