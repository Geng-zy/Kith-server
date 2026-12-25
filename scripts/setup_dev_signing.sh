#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.0
# Local persistent self-signed code signing helper for Kith-server macOS binaries/bundles.
# Using a fixed local certificate prevents macOS TCC permissions (microphone/screen capture)
# from resetting across repeated local builds (zero personal identifiers hardcoded).

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DEFAULT_IDENTITY="${KITH_DEV_SIGN_IDENTITY:-Kith Local Development}"
APP_ENTITLEMENTS="$ROOT_DIR/Config/Entitlements/KithApp.entitlements"
DAEMON_ENTITLEMENTS="$ROOT_DIR/Config/Entitlements/KithDaemon.entitlements"

usage() {
  cat <<'EOF'
Usage:
  scripts/setup_dev_signing.sh check [--identity "<name>"]
      Inspect local login keychain for a persistent code-signing identity and print setup guidance if absent.

  scripts/setup_dev_signing.sh sign <target_path> [--daemon | --entitlements <plist>] [--identity "<name>"]
      Sign a .app bundle or standalone executable with Hardened Runtime (--options runtime)
      and run `codesign --verify --deep --strict --verbose=2`.

Environment variables:
  KITH_DEV_SIGN_IDENTITY   Override default identity name (default: "Kith Local Development").
EOF
}

find_identity() {
  local identity="$1"
  security find-identity -v -p codesigning 2>/dev/null | grep -F "\"$identity\"" || true
}

print_create_guidance() {
  local identity="$1"
  cat <<EOF
[INFO] Persistent local code-signing identity "$identity" was not found in your login keychain.

To create it once (prevents macOS TCC Microphone/Screen Capture permission resets on rebuild):
  1. Open Keychain Access -> menu: Keychain Access > Certificate Assistant > Create a Certificate...
  2. Name:             $identity
  3. Identity Type:    Self Signed Root
  4. Certificate Type: Code Signing
  5. Click Create, then double-click the certificate in login keychain -> Trust -> Code Signing: Always Trust.

After creating it, verify with:
  bash scripts/setup_dev_signing.sh check --identity "$identity"

And sign any built bundle or daemon binary with:
  bash scripts/setup_dev_signing.sh sign /path/to/Kith.app
  bash scripts/setup_dev_signing.sh sign /path/to/KithDaemon --daemon
EOF
}

cmd="${1:-check}"
if [[ "$cmd" == "-h" || "$cmd" == "--help" ]]; then
  usage
  exit 0
fi
shift || true

case "$cmd" in
  check)
    identity="$DEFAULT_IDENTITY"
    while (( $# > 0 )); do
      case "$1" in
        --identity)
          shift
          identity="${1:-}"
          ;;
        *)
          echo "[FAIL] Unknown argument for check: $1" >&2
          usage >&2
          exit 2
          ;;
      esac
      shift || true
    done

    if [[ -z "$identity" ]]; then
      echo "[FAIL] Identity name must not be empty." >&2
      exit 2
    fi

    matched=$(find_identity "$identity")
    if [[ -n "$matched" ]]; then
      echo "[PASS] Found persistent local code-signing identity:"
      echo "$matched"
      exit 0
    else
      print_create_guidance "$identity"
      exit 0
    fi
    ;;

  sign)
    if (( $# < 1 )); then
      echo "[FAIL] Missing <target_path> for sign command." >&2
      usage >&2
      exit 2
    fi
    target="$1"
    shift

    identity="$DEFAULT_IDENTITY"
    entitlements="$APP_ENTITLEMENTS"

    while (( $# > 0 )); do
      case "$1" in
        --daemon)
          entitlements="$DAEMON_ENTITLEMENTS"
          ;;
        --entitlements)
          shift
          entitlements="${1:-}"
          ;;
        --identity)
          shift
          identity="${1:-}"
          ;;
        *)
          echo "[FAIL] Unknown argument for sign: $1" >&2
          usage >&2
          exit 2
          ;;
      esac
      shift || true
    done

    if [[ ! -e "$target" ]]; then
      echo "[FAIL] Target does not exist: $target" >&2
      exit 1
    fi
    if [[ ! -f "$entitlements" ]]; then
      echo "[FAIL] Entitlements file not found: $entitlements" >&2
      exit 1
    fi
    if [[ -z "$identity" ]]; then
      echo "[FAIL] Identity name must not be empty." >&2
      exit 2
    fi

    matched=$(find_identity "$identity")
    if [[ -z "$matched" ]]; then
      echo "[FAIL] Code-signing identity \"$identity\" not found." >&2
      print_create_guidance "$identity" >&2
      exit 1
    fi

    echo "=== Signing $target with identity \"$identity\" (Hardened Runtime) ==="
    codesign \
      --force \
      --options runtime \
      --timestamp=none \
      --entitlements "$entitlements" \
      --sign "$identity" \
      "$target"

    echo "=== Verifying signature ($target) ==="
    codesign --verify --deep --strict --verbose=2 "$target"
    echo "[PASS] Successfully signed and verified: $target"
    ;;

  *)
    echo "[FAIL] Unknown subcommand: $cmd" >&2
    usage >&2
    exit 2
    ;;
esac
