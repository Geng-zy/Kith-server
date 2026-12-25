#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.0
# Static governance, sanitization, dependency-lock, and anti-faking guard for Kith-server.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

failures=0
fail() {
  echo "[FAIL] $1" >&2
  failures=$((failures + 1))
}

pass() {
  echo "[PASS] $1"
}

echo "=== 1. Public Repo Sanitization Scan ==="
# Generic patterns only: block hardcoded local home directories and private collaboration wording.
# Exclude this script itself so its pattern definitions never self-trigger.
SANITIZE_RE='/(Users|home)/[A-Za-z0-9._-]+/|Remote Control|双机|监理|执行面|控制面'

if grep -rnIE "$SANITIZE_RE" \
  --exclude-dir=.git \
  --exclude-dir=.build \
  --exclude-dir=DerivedData \
  --exclude-dir=.swiftpm \
  --exclude=ci_guard.sh \
  .; then
  fail "Sanitization scan matched hardcoded home directory path or private collaboration text."
else
  pass "Sanitization scan clean."
fi

echo "=== 2. Zero Excluded-Vendor / MCP Scan (Sources, Tests, Package Manifests) ==="
EXCLUDED_VENDOR_RE='Anthro''pic|Clau''de|Rat''tle|Model Context Protocol'
if grep -rnIE "$EXCLUDED_VENDOR_RE" Sources Tests Package.swift Package.resolved 2>/dev/null; then
  fail "Detected excluded vendor/protocol keywords in Swift sources or package manifests."
else
  pass "Zero excluded vendor/protocol references in Sources, Tests, and Package manifests."
fi
if grep -rnE '\bMCP\b' Sources Tests Package.swift Package.resolved 2>/dev/null; then
  fail "Detected MCP reference in Swift sources or package manifests."
else
  pass "Zero MCP references in Sources, Tests, and Package manifests."
fi

echo "=== 3. Package.resolved Stability & Exact MLX Alignment Check ==="
if [[ ! -f Package.resolved ]]; then
  fail "Package.resolved is missing."
else
  if python3 - <<'PY'
import json, re, sys
data = json.load(open("Package.resolved", encoding="utf-8"))
pins = data.get("pins", [])
if not pins:
    print("Package.resolved contains no pins.", file=sys.stderr)
    sys.exit(1)

prerelease_re = re.compile(r"(alpha|beta|rc|nightly)", re.IGNORECASE)
by_id = {}
errors = []
for pin in pins:
    ident = pin.get("identity", "").lower()
    state = pin.get("state", {})
    ver = state.get("version") or ""
    branch = state.get("branch") or ""
    by_id[ident] = ver
    if branch:
        errors.append(f"Branch pin forbidden: {ident} -> branch={branch}")
    if prerelease_re.search(ver):
        errors.append(f"Prerelease dependency forbidden: {ident}=={ver}")

expected = {
    "mlx-swift": "0.33.1",
    "mlx-swift-lm": "3.33.0",
    "mlx-audio-swift": "0.2.2",
    "grdb.swift": "7.12.1",
}
for ident, exp_ver in expected.items():
    actual = by_id.get(ident)
    if actual != exp_ver:
        errors.append(f"Expected {ident}=={exp_ver}, found {actual!r}")

if errors:
    for e in errors:
        print(e, file=sys.stderr)
    sys.exit(1)
print(f"Verified {len(pins)} pins; exact MLX/GRDB lock intact: {expected}")
PY
  then
    pass "Package.resolved zero-prerelease and exact alignment check passed."
  else
    fail "Package.resolved validation failed."
  fi
fi

echo "=== 4. Single-File Line Limit (<= 500 lines) ==="
line_violations=0
while IFS= read -r -d '' file; do
  lines=$(wc -l < "$file" | tr -d ' ')
  if (( lines > 500 )); then
    echo "Line limit exceeded ($lines > 500): $file" >&2
    line_violations=$((line_violations + 1))
  fi
done < <(find Sources Tests -type f -name '*.swift' -print0)
if (( line_violations > 0 )); then
  fail "$line_violations Swift file(s) exceed 500 lines."
else
  pass "All Swift files within <= 500 lines."
fi

echo "=== 5. Anti-Faking & Concurrency Hygiene Scan ==="
if grep -rnE '\btry\?' Sources Tests | grep -v 'try?-ok:' ; then
  fail "Bare try? found without // try?-ok: rationale."
else
  pass "No bare try? swallowing found."
fi

if grep -rnE '@unchecked[[:space:]]+Sendable|nonisolated\(unsafe\)' Sources Tests | grep -v 'sendable-ok:' ; then
  fail "Unjustified @unchecked Sendable or nonisolated(unsafe) found."
else
  pass "No unjustified @unchecked Sendable / nonisolated(unsafe) found."
fi

if grep -rnE 'Task\.sleep|asyncAfter' Tests ; then
  fail "Blind wait (Task.sleep / asyncAfter) found in Tests."
else
  pass "No blind wait hacks found in Tests."
fi

echo "=== 6. DAG Boundary Check (KithApp Isolation) ==="
if python3 - <<'PY'
import re, sys
text = open("Package.swift", encoding="utf-8").read()
m = re.search(r'\.executableTarget\s*\(\s*name:\s*"KithApp"[\s\S]*?dependencies:\s*\[([\s\S]*?)\]', text)
if not m:
    print("Could not locate KithApp target in Package.swift", file=sys.stderr)
    sys.exit(1)
deps = m.group(1)
forbidden = ["KithMemory", "KithAI", "KithChannels", "KithDaemon"]
found = [f for f in forbidden if f in deps]
if found:
    print(f"KithApp violates DAG isolation by linking: {found}", file=sys.stderr)
    sys.exit(1)
print("KithApp DAG isolation verified (only KithContracts / KithCore).")
PY
then
  pass "KithApp DAG boundary check passed."
else
  fail "KithApp DAG boundary check failed."
fi

if (( failures > 0 )); then
  echo "CI guard finished with $failures failure(s)." >&2
  exit 1
fi

echo "All CI guard checks passed (0 violations)."
