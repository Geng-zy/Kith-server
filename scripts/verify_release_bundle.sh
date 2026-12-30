#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.1
# Automated 5-gate verification for packaged arm64 Hardened Runtime Kith.app, UDZO DMG, and SHA256SUMS.txt.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="$ROOT_DIR/dist/Kith.app"
DMG_PATH=""
CHECKSUMS_PATH="$ROOT_DIR/dist/SHA256SUMS.txt"

usage() {
  cat <<'EOF'
Usage: scripts/verify_release_bundle.sh [options]

Options:
  --app <path>        Path to packaged Kith.app (default: ./dist/Kith.app)
  --dmg <path>        Path to Kith-<ver>-arm64.dmg (default: ./dist/Kith-*-arm64.dmg)
  --checksums <path>  Path to SHA256SUMS.txt (default: ./dist/SHA256SUMS.txt)
  -h, --help          Show this help message
EOF
}

while (( $# > 0 )); do
  case "$1" in
    --app) [[ $# -ge 2 ]] || { echo "[FAIL] --app requires a value." >&2; exit 2; }; APP_PATH="$2"; shift 2 ;;
    --dmg) [[ $# -ge 2 ]] || { echo "[FAIL] --dmg requires a value." >&2; exit 2; }; DMG_PATH="$2"; shift 2 ;;
    --checksums) [[ $# -ge 2 ]] || { echo "[FAIL] --checksums requires a value." >&2; exit 2; }; CHECKSUMS_PATH="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[FAIL] Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ -z "$DMG_PATH" ]]; then
  for candidate in "$ROOT_DIR"/dist/Kith-*-arm64.dmg; do
    if [[ -f "$candidate" ]]; then
      DMG_PATH="$candidate"
      break
    fi
  done
fi

[[ -d "$APP_PATH" ]] || { echo "[FAIL] Kith.app not found: $APP_PATH" >&2; exit 1; }
[[ -n "$DMG_PATH" && -f "$DMG_PATH" ]] || { echo "[FAIL] DMG not found: ${DMG_PATH:-<none>}" >&2; exit 1; }
[[ -f "$CHECKSUMS_PATH" ]] || { echo "[FAIL] SHA256SUMS.txt not found: $CHECKSUMS_PATH" >&2; exit 1; }

WORK_DIR="$(mktemp -d)"
ATTACHED_MNT=""
cleanup() {
  if [[ -n "$ATTACHED_MNT" ]]; then
    /usr/bin/hdiutil detach "$ATTACHED_MNT" -quiet 2>/dev/null \
      || /usr/bin/hdiutil detach "$ATTACHED_MNT" -force -quiet 2>/dev/null || true
  fi
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo "=== Gate 1: DMG SHA-256, Image Integrity & Layout ==="
(
  cd "$(dirname "$CHECKSUMS_PATH")"
  /usr/bin/shasum -a 256 -c "$(basename "$CHECKSUMS_PATH")"
)
/usr/bin/hdiutil verify "$DMG_PATH" >/dev/null

MNT_DIR="$WORK_DIR/mnt"
mkdir -p "$MNT_DIR"
/usr/bin/hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MNT_DIR" >/dev/null
ATTACHED_MNT="$MNT_DIR"

[[ -d "$MNT_DIR/Kith.app" ]] || { echo "[FAIL] Mounted DMG missing Kith.app." >&2; exit 1; }
[[ -L "$MNT_DIR/Applications" ]] || { echo "[FAIL] Mounted DMG missing /Applications symlink." >&2; exit 1; }
APP_LINK_TARGET="$(readlink "$MNT_DIR/Applications")"
[[ "$APP_LINK_TARGET" == "/Applications" ]] || {
  echo "[FAIL] DMG Applications symlink points to '$APP_LINK_TARGET' instead of '/Applications'." >&2
  exit 1
}
/usr/bin/hdiutil detach "$MNT_DIR" -quiet
ATTACHED_MNT=""
echo "[PASS] Gate 1: SHA-256 verified, DMG image valid, Kith.app & /Applications symlink present."

echo "=== Gate 2: Pure Apple Silicon arm64 Binaries ==="
KITH_APP_BIN="$APP_PATH/Contents/MacOS/KithApp"
KITH_DAEMON_BIN="$APP_PATH/Contents/MacOS/KithDaemon"
for bin in "$KITH_APP_BIN" "$KITH_DAEMON_BIN"; do
  [[ -x "$bin" ]] || { echo "[FAIL] Missing executable: $bin" >&2; exit 1; }
  archs="$(/usr/bin/lipo -archs "$bin")"
  if [[ "$archs" != "arm64" ]]; then
    echo "[FAIL] Expected arm64-only binary for $(basename "$bin"), got '$archs'." >&2
    exit 1
  fi
done
echo "[PASS] Gate 2: KithApp and KithDaemon are both pure arm64."

echo "=== Gate 3: Deep Code Signature & Hardened Runtime ==="
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP_PATH"
for target in "$APP_PATH" "$KITH_DAEMON_BIN"; do
  sig_info="$(/usr/bin/codesign -dvv "$target" 2>&1)"
  if ! printf '%s\n' "$sig_info" | grep -Eq 'flags=0x[0-9a-fA-F]+\([^)]*runtime[^)]*\)'; then
    echo "[FAIL] Hardened Runtime flag missing on: $target" >&2
    exit 1
  fi
done
echo "[PASS] Gate 3: Deep strict signature valid; Hardened Runtime active on Kith.app and KithDaemon."

echo "=== Gate 4: Zero App Sandbox (XML Entitlements via plistlib) ==="
verify_no_sandbox() {
  local target="$1"
  /usr/bin/codesign -d --entitlements :- "$target" 2>/dev/null | python3 -c '
import plistlib, sys
target = sys.argv[1]
raw = sys.stdin.buffer.read()
xml_idx = raw.find(b"<?xml")
if xml_idx == -1:
    print(f"[FAIL] No XML entitlements payload found on {target}", file=sys.stderr)
    sys.exit(1)
data = plistlib.loads(raw[xml_idx:])
if not isinstance(data, dict) or data.get("com.apple.security.app-sandbox") is not False:
    print(f"[FAIL] Expected com.apple.security.app-sandbox == False on {target}, got {data!r}", file=sys.stderr)
    sys.exit(1)
' "$target"
}
verify_no_sandbox "$APP_PATH"
verify_no_sandbox "$KITH_DAEMON_BIN"
echo "[PASS] Gate 4: Parsed entitlements confirm com.apple.security.app-sandbox == false on both binaries."

echo "=== Gate 5: Critical Runtime Assets & macOS 15 Compatibility ==="
/usr/bin/plutil -lint "$APP_PATH/Contents/Info.plist" >/dev/null

METALLIB="$APP_PATH/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib"
[[ -f "$METALLIB" ]] || { echo "[FAIL] Missing default.metallib at $METALLIB" >&2; exit 1; }
METALLIB_BYTES="$(stat -f%z "$METALLIB")"
if (( METALLIB_BYTES <= 1048576 )); then
  echo "[FAIL] default.metallib too small ($METALLIB_BYTES bytes <= 1 MB)." >&2
  exit 1
fi

L10N_RES="$APP_PATH/Contents/Resources/KithServer_KithApp.bundle/Contents/Resources"
[[ -d "$L10N_RES/en.lproj" && -d "$L10N_RES/zh-Hans.lproj" ]] || {
  echo "[FAIL] Missing compiled en.lproj or zh-Hans.lproj inside KithServer_KithApp.bundle." >&2
  exit 1
}

SPAN_CHECKED=0
for bin in "$KITH_APP_BIN" "$KITH_DAEMON_BIN"; do
  if /usr/bin/otool -L "$bin" | grep -q 'libswiftCompatibilitySpan\.dylib'; then
    SPAN_CHECKED=1
    [[ -f "$APP_PATH/Contents/Frameworks/libswiftCompatibilitySpan.dylib" ]] || {
      echo "[FAIL] $(basename "$bin") links libswiftCompatibilitySpan.dylib but Contents/Frameworks copy is missing." >&2
      exit 1
    }
    if ! /usr/bin/otool -l "$bin" | grep -q '@executable_path/../Frameworks'; then
      echo "[FAIL] $(basename "$bin") missing @executable_path/../Frameworks LC_RPATH." >&2
      exit 1
    fi
  fi
done
echo "[PASS] Gate 5: Info.plist OK, default.metallib ($METALLIB_BYTES B), en/zh-Hans lproj, and Span compat (checked=$SPAN_CHECKED) verified."
echo "=== All 5 Release Bundle Verification Gates PASSED ==="
