#!/bin/bash
# Build WOSM.app for macOS 10.13+ (x86_64) with an embedded Swift runtime.
# Usage: scripts/build-app.sh [debug|release]   -> build/WOSM.app
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP="$ROOT/build/WOSM.app"
TOOLCHAIN="$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain"
RUNTIME_DIRS=(
  "$TOOLCHAIN/usr/lib/swift-5.0/macosx"
  "$TOOLCHAIN/usr/lib/swift-5.5/macosx"
)

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN="$BIN_DIR/WOSM"
[ -x "$BIN" ] || { echo "missing executable $BIN"; exit 1; }

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/WOSM"
# Let the executable find the embedded Swift runtime on macOS < 10.14.4.
if ! otool -l "$APP/Contents/MacOS/WOSM" | grep -q '@executable_path/\.\./Frameworks'; then
  install_name_tool -add_rpath '@executable_path/../Frameworks' "$APP/Contents/MacOS/WOSM"
fi
cp "$ROOT/scripts/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# SwiftPM resource bundle(s) referenced through Bundle.module.
for bundle in "$BIN_DIR"/*.bundle; do
  [ -d "$bundle" ] || continue
  cp -R "$bundle" "$APP/Contents/Resources/"
done
if [ -f "$ROOT/Assets/AppIcon.icns" ]; then
  cp "$ROOT/Assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

echo "==> embedding Swift runtime for macOS < 10.14.4"
find_runtime_lib() {
  local name="$1"
  for dir in "${RUNTIME_DIRS[@]}"; do
    if [ -f "$dir/$name" ]; then
      echo "$dir/$name"
      return 0
    fi
  done
  return 1
}
# Transitively collect every @rpath Swift dylib the binary (and embedded libs) need.
# bash 3.2 compatible: track visited library names in a temp file.
SEEN_FILE="$(mktemp)"
trap 'rm -f "$SEEN_FILE"' EXIT
scan_queue=("$APP/Contents/MacOS/WOSM")
while [ ${#scan_queue[@]} -gt 0 ]; do
  current="${scan_queue[0]}"
  scan_queue=("${scan_queue[@]:1}")
  while IFS= read -r dep; do
    name="$(basename "$dep")"
    case "$dep" in
      @rpath/libswift*)
        if ! grep -qx "$name" "$SEEN_FILE"; then
          echo "$name" >> "$SEEN_FILE"
          src="$(find_runtime_lib "$name" || true)"
          if [ -n "$src" ]; then
            cp "$src" "$APP/Contents/Frameworks/$name"
            chmod u+w "$APP/Contents/Frameworks/$name"
            scan_queue+=("$APP/Contents/Frameworks/$name")
          fi
        fi
        ;;
    esac
  done < <(otool -L "$current" | tail -n +2 | awk '{print $1}')
done
echo "    embedded: $(ls "$APP/Contents/Frameworks" | wc -l | tr -d ' ') libraries"

# Ad-hoc sign so Gatekeeper/arm64 tooling accepts the bundle layout.
if command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - --timestamp=none "$APP/Contents/Frameworks/"*.dylib >/dev/null 2>&1 || true
  codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 || true
fi

echo "==> done: $APP"
