#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.0
# Mandatory xcodebuild test gate for MLX / Metal targets (anti-fake-green-light).

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

DERIVED_DATA="${KITH_DERIVED_DATA:-$ROOT_DIR/DerivedData/ci-gate}"
LOG_FILE="${KITH_XCODEBUILD_LOG:-$DERIVED_DATA/xcodebuild-test.log}"
SCHEME="${KITH_TEST_SCHEME:-KithServer-Package}"

mkdir -p "$DERIVED_DATA"

echo "=== Xcode Toolchain Baseline ==="
xcodebuild -version

echo "=== Running xcodebuild test (scheme: $SCHEME, destination: platform=macOS,arch=arm64) ==="
set +e
xcodebuild test \
  -scheme "$SCHEME" \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED_DATA" \
  2>&1 | tee "$LOG_FILE"
XCODE_EXIT=${PIPESTATUS[0]}
set -e

if (( XCODE_EXIT != 0 )); then
  echo "[FAIL] xcodebuild test exited with code $XCODE_EXIT" >&2
  exit "$XCODE_EXIT"
fi

echo "=== Verifying Zero Project Compiler Warnings ==="
PROJECT_WARNINGS=$(grep -E "^${ROOT_DIR}/(Sources|Tests)/.*: warning:" "$LOG_FILE" || true)
if [[ -n "$PROJECT_WARNINGS" ]]; then
  echo "[FAIL] Compiler warnings detected in project Sources/Tests:" >&2
  echo "$PROJECT_WARNINGS" >&2
  exit 1
fi
echo "[PASS] Zero compiler warnings in project Sources/Tests."

echo "=== Verifying Executed Test Count > 0 and 0 Failures ==="
python3 - "$LOG_FILE" <<'PY'
import re, sys

log = open(sys.argv[1], encoding="utf-8", errors="replace").read()

# Parse Swift Testing summary lines: "Test run with N tests in M suites passed ..."
swift_testing_runs = re.findall(r"Test run with (\d+) tests? in \d+ suites? (passed|failed)", log)
# Parse XCTest summary lines: "Executed N tests, with M failures"
xctest_runs = re.findall(r"Executed (\d+) tests?, with (\d+) failures?", log)

total_executed = 0
total_failed = 0

for count_s, status in swift_testing_runs:
    c = int(count_s)
    total_executed += c
    if status != "passed":
        total_failed += 1

for count_s, fail_s in xctest_runs:
    c = int(count_s)
    f = int(fail_s)
    total_executed += c
    total_failed += f

if total_executed <= 0:
    print("[FAIL] Executed test count is 0 (fake green light rejected).", file=sys.stderr)
    sys.exit(1)

if total_failed > 0:
    print(f"[FAIL] Detected {total_failed} test failure(s).", file=sys.stderr)
    sys.exit(1)

print(f"[PASS] Verified executed tests = {total_executed}, failures = 0.")
PY

echo "=== Verifying mlx-swift_Cmlx.bundle and Compiled default.metallib ==="
BUNDLE_PATH=$(find "$DERIVED_DATA/Build/Products" -type d -name "mlx-swift_Cmlx.bundle" | head -n 1 || true)
if [[ -z "$BUNDLE_PATH" ]]; then
  echo "[FAIL] mlx-swift_Cmlx.bundle not found under $DERIVED_DATA/Build/Products" >&2
  exit 1
fi
echo "[PASS] Found MLX Metal bundle: $BUNDLE_PATH"

METALLIB_PATH=$(find "$BUNDLE_PATH" -type f -name "default.metallib" | head -n 1 || true)
if [[ -z "$METALLIB_PATH" ]]; then
  echo "[FAIL] Compiled default.metallib not found inside $BUNDLE_PATH" >&2
  exit 1
fi
METALLIB_SIZE=$(stat -f%z "$METALLIB_PATH")
if (( METALLIB_SIZE <= 0 )); then
  echo "[FAIL] default.metallib is empty ($METALLIB_PATH)" >&2
  exit 1
fi
echo "[PASS] Verified compiled default.metallib ($METALLIB_SIZE bytes): $METALLIB_PATH"

echo "=== xcodebuild Anti-Fake-Green-Light Gate PASSED ==="
