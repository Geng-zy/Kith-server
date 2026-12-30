#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Builds arm64 Release Kith.app (Hardened Runtime, zero App Sandbox), packages UDZO DMG, and writes SHA256SUMS.txt.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

INFO_PLIST_SRC="$ROOT_DIR/Config/Info.plist"
APP_ENTITLEMENTS="$ROOT_DIR/Config/Entitlements/KithApp.entitlements"
DAEMON_ENTITLEMENTS="$ROOT_DIR/Config/Entitlements/KithDaemon.entitlements"
SCHEME="${KITH_PACKAGE_SCHEME:-KithServer-Package}"
SIGN_IDENTITY="${KITH_SIGN_IDENTITY:--}"
DERIVED_DATA="${KITH_RELEASE_DERIVED_DATA:-$ROOT_DIR/DerivedData/release-package}"

VERSION=""
OUTPUT_DIR="$ROOT_DIR/dist"
PRODUCTS_DIR=""

usage() {
  cat <<'EOF'
Usage: scripts/package_dmg.sh [options]

Options:
  --version <MAJOR.MINOR.PATCH>  Release semantic version (default: Config/Info.plist CFBundleShortVersionString)
  --output-dir <dir>             Output directory for Kith.app, Kith-<ver>-arm64.dmg, and SHA256SUMS.txt (default: ./dist)
  --products-dir <dir>           Reuse existing arm64 Release Build/Products/Release directory (skips xcodebuild)
  -h, --help                     Show this help message
EOF
}

while (( $# > 0 )); do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || { echo "[FAIL] --version requires a value." >&2; exit 2; }
      VERSION="$2"
      shift 2
      ;;
    --output-dir)
      [[ $# -ge 2 ]] || { echo "[FAIL] --output-dir requires a value." >&2; exit 2; }
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --products-dir)
      [[ $# -ge 2 ]] || { echo "[FAIL] --products-dir requires a value." >&2; exit 2; }
      PRODUCTS_DIR="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[FAIL] Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

for req_file in "$INFO_PLIST_SRC" "$APP_ENTITLEMENTS" "$DAEMON_ENTITLEMENTS"; do
  [[ -f "$req_file" ]] || { echo "[FAIL] Required config file missing: $req_file" >&2; exit 1; }
  /usr/bin/plutil -lint "$req_file" >/dev/null
done

if [[ -z "$VERSION" ]]; then
  VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$INFO_PLIST_SRC")"
fi
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "[FAIL] Version must be strict MAJOR.MINOR.PATCH (got: '$VERSION')." >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

if [[ -z "$PRODUCTS_DIR" ]]; then
  echo "=== 1. Building arm64 Release binaries (scheme: $SCHEME) ==="
  mkdir -p "$DERIVED_DATA"
  xcodebuild build \
    -scheme "$SCHEME" \
    -configuration Release \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$DERIVED_DATA" \
    > "$WORK_DIR/xcodebuild-release.log" 2>&1 || {
      echo "[FAIL] xcodebuild Release build failed. Tail of build log:" >&2
      tail -n 60 "$WORK_DIR/xcodebuild-release.log" >&2
      exit 1
    }
  PRODUCTS_DIR="$DERIVED_DATA/Build/Products/Release"
else
  echo "=== 1. Reusing provided Release products directory ==="
  [[ -d "$PRODUCTS_DIR" ]] || { echo "[FAIL] Products directory not found: $PRODUCTS_DIR" >&2; exit 1; }
fi

for req_bin in KithApp KithDaemon; do
  [[ -x "$PRODUCTS_DIR/$req_bin" ]] || { echo "[FAIL] Missing Release binary: $PRODUCTS_DIR/$req_bin" >&2; exit 1; }
done
[[ -s "$PRODUCTS_DIR/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" ]] || {
  echo "[FAIL] Missing compiled default.metallib in mlx-swift_Cmlx.bundle." >&2
  exit 1
}
[[ -d "$PRODUCTS_DIR/KithServer_KithApp.bundle" ]] || {
  echo "[FAIL] Missing KithServer_KithApp.bundle localization bundle." >&2
  exit 1
}

echo "=== 2. Assembling Kith.app (v${VERSION}) ==="
APP_DIR="$WORK_DIR/Kith.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$INFO_PLIST_SRC" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleVersion -string "$VERSION" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -lint "$APP_DIR/Contents/Info.plist" >/dev/null

install -m 0755 "$PRODUCTS_DIR/KithApp" "$APP_DIR/Contents/MacOS/KithApp"
install -m 0755 "$PRODUCTS_DIR/KithDaemon" "$APP_DIR/Contents/MacOS/KithDaemon"

# Bundle macOS compatibility Span runtime only when referenced by compiled binaries (for macOS 15 Sequoia).
SPAN_NEEDED=0
for bin_name in KithApp KithDaemon; do
  if /usr/bin/otool -L "$APP_DIR/Contents/MacOS/$bin_name" | grep -q 'libswiftCompatibilitySpan\.dylib'; then
    SPAN_NEEDED=1
  fi
done

if (( SPAN_NEEDED == 1 )); then
  XCODE_DEV="$(xcode-select -p)"
  SPAN_DYLIB="$(find "$XCODE_DEV/Toolchains" -path '*/macosx/libswiftCompatibilitySpan.dylib' -type f 2>/dev/null | head -n 1 || true)"
  if [[ -z "$SPAN_DYLIB" ]]; then
    echo "[FAIL] Binary references libswiftCompatibilitySpan.dylib, but toolchain dylib was not found." >&2
    exit 1
  fi
  mkdir -p "$APP_DIR/Contents/Frameworks"
  install -m 0755 "$SPAN_DYLIB" "$APP_DIR/Contents/Frameworks/libswiftCompatibilitySpan.dylib"
  for bin_name in KithApp KithDaemon; do
    BIN_PATH="$APP_DIR/Contents/MacOS/$bin_name"
    if /usr/bin/otool -L "$BIN_PATH" | grep -q 'libswiftCompatibilitySpan\.dylib'; then
      if ! /usr/bin/otool -l "$BIN_PATH" | grep -q '@executable_path/../Frameworks'; then
        install_name_tool -add_rpath '@executable_path/../Frameworks' "$BIN_PATH"
      fi
    fi
  done
  echo "[PASS] Embedded Contents/Frameworks/libswiftCompatibilitySpan.dylib for macOS 15 compatibility."
fi

# Copy all SwiftPM resource bundles into Contents/Resources (verified via resource_bundle_accessor.swift & Cmlx device.cpp).
BUNDLE_COUNT=0
for bundle_src in "$PRODUCTS_DIR"/*.bundle; do
  [[ -d "$bundle_src" ]] || continue
  bundle_name="$(basename "$bundle_src")"
  /usr/bin/ditto "$bundle_src" "$APP_DIR/Contents/Resources/$bundle_name"
  BUNDLE_COUNT=$((BUNDLE_COUNT + 1))
done
if (( BUNDLE_COUNT == 0 )); then
  echo "[FAIL] Zero SwiftPM resource bundles found under $PRODUCTS_DIR." >&2
  exit 1
fi
[[ -s "$APP_DIR/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" ]] || {
  echo "[FAIL] Packaged Kith.app missing default.metallib." >&2
  exit 1
}
[[ -d "$APP_DIR/Contents/Resources/KithServer_KithApp.bundle/Contents/Resources/zh-Hans.lproj" ]] || {
  echo "[FAIL] Packaged Kith.app missing compiled localization bundle." >&2
  exit 1
}
echo "[PASS] Packaged $BUNDLE_COUNT SwiftPM resource bundles into Contents/Resources/."

echo "=== 3. Inside-out Hardened Runtime Signing (No App Sandbox) ==="
TIMESTAMP_ARGS=(--timestamp=none)
if [[ "$SIGN_IDENTITY" == "Developer ID Application:"* || "${KITH_CODESIGN_TIMESTAMP:-0}" == "1" ]]; then
  TIMESTAMP_ARGS=(--timestamp)
fi
/usr/bin/xattr -cr "$APP_DIR"

if [[ -d "$APP_DIR/Contents/Frameworks" ]]; then
  for dylib in "$APP_DIR/Contents/Frameworks"/*.dylib; do
    [[ -f "$dylib" ]] || continue
    /usr/bin/codesign --force --options runtime "${TIMESTAMP_ARGS[@]}" --sign "$SIGN_IDENTITY" "$dylib"
  done
fi

for bundle in "$APP_DIR/Contents/Resources"/*.bundle; do
  [[ -d "$bundle" ]] || continue
  /usr/bin/codesign --force --options runtime "${TIMESTAMP_ARGS[@]}" --sign "$SIGN_IDENTITY" "$bundle"
done

/usr/bin/codesign --force --options runtime "${TIMESTAMP_ARGS[@]}" \
  --entitlements "$DAEMON_ENTITLEMENTS" \
  --sign "$SIGN_IDENTITY" \
  "$APP_DIR/Contents/MacOS/KithDaemon"

/usr/bin/codesign --force --options runtime "${TIMESTAMP_ARGS[@]}" \
  --entitlements "$APP_ENTITLEMENTS" \
  --sign "$SIGN_IDENTITY" \
  "$APP_DIR"

/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP_DIR"
echo "[PASS] codesign --verify --deep --strict passed."

echo "=== 4. Creating UDZO DMG & SHA256SUMS.txt ==="
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"

DMG_NAME="Kith-${VERSION}-arm64.dmg"
DMG_STAGE="$WORK_DIR/dmg-staging"
mkdir -p "$DMG_STAGE"
/usr/bin/ditto "$APP_DIR" "$DMG_STAGE/Kith.app"
ln -s /Applications "$DMG_STAGE/Applications"

rm -rf "$OUTPUT_DIR/Kith.app" "$OUTPUT_DIR/$DMG_NAME" "$OUTPUT_DIR/SHA256SUMS.txt"
/usr/bin/ditto "$APP_DIR" "$OUTPUT_DIR/Kith.app"

/usr/bin/hdiutil create \
  -volname "Kith" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  "$OUTPUT_DIR/$DMG_NAME" \
  >/dev/null

(
  cd "$OUTPUT_DIR"
  /usr/bin/shasum -a 256 "$DMG_NAME" > SHA256SUMS.txt
  /usr/bin/shasum -a 256 -c SHA256SUMS.txt
)

echo "[PASS] Packaging complete: $OUTPUT_DIR/Kith.app, $OUTPUT_DIR/$DMG_NAME, $OUTPUT_DIR/SHA256SUMS.txt"
