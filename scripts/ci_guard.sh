#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.1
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

# Also verify vendored static C sqlite-vec amalgamation exact version & zero prerelease.
vec_header = "Sources/CSQLiteVec/include/sqlite-vec.h"
try:
    hdr = open(vec_header, encoding="utf-8").read()
except OSError as exc:
    print(f"Missing vendored sqlite-vec header {vec_header}: {exc}", file=sys.stderr)
    sys.exit(1)
if '#define SQLITE_VEC_VERSION "v0.1.9"' not in hdr or '#define SQLITE_VEC_SOURCE "e9f598abfa0c06b328d8fe5da9c3760cce74be10"' not in hdr:
    print("Expected vendored sqlite-vec v0.1.9 (commit e9f598abfa0c06b328d8fe5da9c3760cce74be10).", file=sys.stderr)
    sys.exit(1)

print(f"Verified {len(pins)} pins; exact MLX/GRDB/sqlite-vec lock intact: {expected}, sqlite-vec=v0.1.9")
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

echo "=== 5b. Empty Catch, SQL Interpolation & Shell Injection Scan (Sources/) ==="
if python3 - <<'PY'
import glob, re, sys

def strip_comments_preserving_strings(src: str) -> str:
    """Removes Swift // and /* */ comments while preserving string literals intact."""
    out = []
    i = 0
    n = len(src)
    while i < n:
        ch = src[i]
        # Raw/regular triple-quoted string
        if src[i:i+3] == '"""':
            out.append('"""')
            i += 3
            while i < n and src[i:i+3] != '"""':
                if src[i] == '\\' and i + 1 < n:
                    out.append(src[i:i+2])
                    i += 2
                else:
                    out.append(src[i])
                    i += 1
            if i < n:
                out.append('"""')
                i += 3
            continue
        # Single-line string literal
        if ch == '"':
            out.append(ch)
            i += 1
            while i < n and src[i] != '"':
                if src[i] == '\\' and i + 1 < n:
                    out.append(src[i:i+2])
                    i += 2
                else:
                    out.append(src[i])
                    i += 1
            if i < n:
                out.append('"')
                i += 1
            continue
        # Line comment
        if src[i:i+2] == '//':
            while i < n and src[i] != '\n':
                i += 1
            continue
        # Block comment (supports nesting)
        if src[i:i+2] == '/*':
            depth = 1
            i += 2
            while i < n and depth > 0:
                if src[i:i+2] == '/*':
                    depth += 1
                    i += 2
                elif src[i:i+2] == '*/':
                    depth -= 1
                    i += 2
                else:
                    if src[i] == '\n':
                        out.append('\n')
                    i += 1
            continue
        out.append(ch)
        i += 1
    return ''.join(out)

empty_catch_re = re.compile(r'\bcatch\b[^{]*\{\s*\}')
string_lit_re = re.compile(r'"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"')
sql_dml_re = re.compile(
    r'\bSELECT\b[\s\S]*\bFROM\b|\bINSERT\s+(?:OR\s+\w+\s+)?INTO\b|\bUPDATE\b[\s\S]*\bSET\b|\bDELETE\s+FROM\b',
    re.IGNORECASE,
)
shell_bin_re = re.compile(r'"(?:/bin/sh|/bin/zsh|/bin/bash|/usr/bin/bash|sh|zsh|bash)"')
shell_inline_re = re.compile(r'(?:/bin/sh|/bin/zsh|/bin/bash|\bbash\b)[^"\n]*\s-c\b')

errors = []
for path in sorted(glob.glob("Sources/**/*.swift", recursive=True)):
    raw = open(path, encoding="utf-8").read()
    # 1. Empty catch {} (raw source, so commented non-empty catch blocks are allowed)
    for m in empty_catch_re.finditer(raw):
        line_no = raw.count('\n', 0, m.start()) + 1
        errors.append(f"[EMPTY_CATCH] {path}:{line_no}: empty catch block swallows errors without rationale.")

    code = strip_comments_preserving_strings(raw)

    # 2. SQL DML string interpolation
    for m in string_lit_re.finditer(code):
        lit = m.group(0)
        if '\\(' in lit and sql_dml_re.search(lit):
            line_no = code.count('\n', 0, m.start()) + 1
            errors.append(f"[SQL_INTERP] {path}:{line_no}: interpolated SQL DML string detected; use parameterized bindings.")

    # 3. Shell -c command invocation
    for m in shell_inline_re.finditer(code):
        line_no = code.count('\n', 0, m.start()) + 1
        errors.append(f"[SHELL_INJECTION] {path}:{line_no}: inline shell -c command string detected.")
    if shell_bin_re.search(code) and '"-c"' in code:
        errors.append(f"[SHELL_INJECTION] {path}: invokes shell executable with -c flag; pass executableURL + argument array directly.")

if errors:
    for e in errors:
        print(e, file=sys.stderr)
    sys.exit(1)
print("Verified 0 empty catches, 0 SQL DML interpolations, and 0 shell -c invocations in Sources/.")
PY
then
  pass "Empty catch, SQL interpolation, and shell injection scan clean."
else
  fail "Detected empty catch, SQL DML interpolation, or shell -c injection pattern in Sources/."
fi

echo "=== 6. DAG Boundary Check (KithApp Manifest & Source Isolation) ==="
if python3 - <<'PY'
import glob, re, sys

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

def strip_comments(src: str) -> str:
    out = []
    i = 0
    n = len(src)
    while i < n:
        if src[i:i+2] == '//':
            while i < n and src[i] != '\n':
                i += 1
            continue
        if src[i:i+2] == '/*':
            depth = 1
            i += 2
            while i < n and depth > 0:
                if src[i:i+2] == '/*':
                    depth += 1
                    i += 2
                elif src[i:i+2] == '*/':
                    depth -= 1
                    i += 2
                else:
                    if src[i] == '\n':
                        out.append('\n')
                    i += 1
            continue
        out.append(src[i])
        i += 1
    return ''.join(out)

forbidden_import_re = re.compile(
    r'^\s*(?:@\w+\s+)*import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(KithMemory|KithAI|KithChannels|KithDaemon|GRDB|MLX\w*)\b',
    re.MULTILINE,
)
import_errors = []
for path in sorted(glob.glob("Sources/KithApp/**/*.swift", recursive=True)):
    cleaned = strip_comments(open(path, encoding="utf-8").read())
    for match in forbidden_import_re.finditer(cleaned):
        line_no = cleaned.count('\n', 0, match.start()) + 1
        import_errors.append(f"[KITHAPP_IMPORT] {path}:{line_no}: forbidden import '{match.group(1)}' in KithApp.")

if import_errors:
    for err in import_errors:
        print(err, file=sys.stderr)
    sys.exit(1)

print("KithApp DAG isolation verified (manifest & source imports: only KithContracts / KithCore).")
PY
then
  pass "KithApp DAG boundary check passed."
else
  fail "KithApp DAG boundary check failed."
fi

echo "=== 7. KithApp Zero-Hardcoded UI Display String Guard ==="
if python3 - <<'PY'
import glob, re, sys

ui_literal_re = re.compile(
    r'(?:\b(?:Text|Button|Label|Toggle|Section|Picker)\s*\(\s*"|\.(?:navigationTitle|help)\s*\(\s*")'
)

errors = []
for path in sorted(glob.glob("Sources/KithApp/**/*.swift", recursive=True)):
    raw_lines = open(path, encoding="utf-8").read().splitlines()
    in_block_comment = False
    for idx, line in enumerate(raw_lines, start=1):
        stripped = line.strip()
        if in_block_comment:
            if '*/' in stripped:
                in_block_comment = False
            continue
        if stripped.startswith('/*'):
            if '*/' not in stripped:
                in_block_comment = True
            continue
        if stripped.startswith('//'):
            continue
        if 'l10n-ok:' in line:
            continue
        code_part = line.split('//', 1)[0]
        if ui_literal_re.search(code_part):
            errors.append(
                f"[HARDCODED_UI_STRING] {path}:{idx}: bare string literal in SwiftUI display API; use L10n.text/localized (or // l10n-ok:)."
            )

if errors:
    for err in errors:
        print(err, file=sys.stderr)
    sys.exit(1)

print("Verified 0 hardcoded UI display string literals in Sources/KithApp/.")
PY
then
  pass "KithApp zero-hardcoded UI string guard passed."
else
  fail "KithApp zero-hardcoded UI string guard failed."
fi

echo "=== 8. 100% MITNC-1.1 SPDX License Header Coverage ==="
if python3 - <<'PY'
import glob, sys

expected_spdx = "SPDX-License-Identifier: LicenseRef-MITNC-1.1"
swift_files = ["Package.swift"] + sorted(glob.glob("Sources/**/*.swift", recursive=True)) + sorted(glob.glob("Tests/**/*.swift", recursive=True))
missing = []
for path in swift_files:
    try:
        head = open(path, encoding="utf-8").read().splitlines()[:5]
    except OSError as exc:
        missing.append(f"{path} (read error: {exc})")
        continue
    if not any(expected_spdx in line for line in head):
        missing.append(path)

if missing:
    for item in missing:
        print(f"[MISSING_SPDX] {item}", file=sys.stderr)
    sys.exit(1)

print(f"Verified {len(swift_files)}/{len(swift_files)} Swift files carry {expected_spdx}.")
PY
then
  pass "100% MITNC-1.1 SPDX header coverage passed."
else
  fail "One or more Swift files are missing SPDX-License-Identifier: LicenseRef-MITNC-1.1."
fi

echo "=== 9. Dependency / THIRD_PARTY_NOTICES Reconciliation & Zero RVC/GPL Static Links ==="
if python3 - <<'PY'
import glob, json, re, sys

resolved = json.load(open("Package.resolved", encoding="utf-8"))
pins = resolved.get("pins", [])
notices_text = open("THIRD_PARTY_NOTICES.md", encoding="utf-8").read().lower()

prerelease_re = re.compile(r"(alpha|beta|rc|dev|nightly)", re.IGNORECASE)
forbidden_pkg_tokens = ["anthro" + "pic", "clau" + "de", "rvc", "rubberband", "gpl"]

errors = []
if not pins:
    errors.append("Package.resolved contains zero pins.")

for pin in pins:
    ident = (pin.get("identity") or "").strip()
    ident_lower = ident.lower()
    location_lower = (pin.get("location") or "").lower()
    state = pin.get("state") or {}
    version = (state.get("version") or "").strip()
    branch = (state.get("branch") or "").strip()

    if not ident:
        errors.append("Package.resolved entry missing identity.")
        continue
    if branch:
        errors.append(f"[BRANCH_PIN] {ident} uses forbidden branch '{branch}'.")
    if not version or prerelease_re.search(version):
        errors.append(f"[PRERELEASE_PIN] {ident} has empty or prerelease version '{version}'.")
    for tok in forbidden_pkg_tokens:
        if tok in ident_lower or tok in location_lower:
            errors.append(f"[FORBIDDEN_PACKAGE] {ident} ({location_lower}) matches forbidden token '{tok}'.")
    if ident_lower not in notices_text:
        errors.append(f"[UNLISTED_NOTICE] Package.resolved pin '{ident}' ({version}) is missing from THIRD_PARTY_NOTICES.md.")

if not glob.glob("Sources/CSQLiteVec/**/*", recursive=True):
    errors.append("[MISSING_VENDORED] Sources/CSQLiteVec directory is missing.")
elif "sqlite-vec" not in notices_text:
    errors.append("[UNLISTED_NOTICE] Vendored sqlite-vec is missing from THIRD_PARTY_NOTICES.md.")

def strip_comments_preserving_strings(src: str) -> str:
    out, i, n = [], 0, len(src)
    while i < n:
        if src[i:i+3] == '"""':
            out.append('"""')
            i += 3
            while i < n and src[i:i+3] != '"""':
                if src[i] == '\\' and i + 1 < n:
                    out.append(src[i:i+2]); i += 2
                else:
                    out.append(src[i]); i += 1
            if i < n:
                out.append('"""'); i += 3
            continue
        if src[i] == '"':
            out.append('"'); i += 1
            while i < n and src[i] != '"':
                if src[i] == '\\' and i + 1 < n:
                    out.append(src[i:i+2]); i += 2
                else:
                    out.append(src[i]); i += 1
            if i < n:
                out.append('"'); i += 1
            continue
        if src[i:i+2] == "//":
            while i < n and src[i] != "\n":
                i += 1
            continue
        if src[i:i+2] == "/*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if src[i:i+2] == "/*":
                    depth += 1; i += 2
                elif src[i:i+2] == "*/":
                    depth -= 1; i += 2
                else:
                    if src[i] == "\n":
                        out.append("\n")
                    i += 1
            continue
        out.append(src[i])
        i += 1
    return "".join(out)

rvc_code_re = re.compile(r"\b(?:rvc|rvc_webui|retrieval[-_]based[-_]voice[-_]conversion)\b", re.IGNORECASE)
for path in ["Package.swift"] + sorted(glob.glob("Sources/**/*.swift", recursive=True)):
    cleaned = strip_comments_preserving_strings(open(path, encoding="utf-8").read())
    for m in rvc_code_re.finditer(cleaned):
        line_no = cleaned.count("\n", 0, m.start()) + 1
        errors.append(f"[FORBIDDEN_RVC_CODE] {path}:{line_no}: detected forbidden RVC reference '{m.group(0)}' in code/manifest.")

if errors:
    for err in errors:
        print(err, file=sys.stderr)
    sys.exit(1)

print(f"Verified all {len(pins)} Package.resolved pins + vendored sqlite-vec reconciled in THIRD_PARTY_NOTICES.md, 0 prerelease, 0 RVC/GPL static links.")
PY
then
  pass "Dependency / THIRD_PARTY_NOTICES reconciliation and zero RVC/GPL static link check passed."
else
  fail "Dependency / THIRD_PARTY_NOTICES reconciliation or zero RVC/GPL check failed."
fi

echo "=== 10. Governance & Living Documentation Completeness + License Baseline ==="
REQUIRED_DOCS=(
  "LICENSE"
  "THIRD_PARTY_NOTICES.md"
  "CONTRIBUTING.md"
  "SECURITY.md"
  "README.md"
  "ARCHITECTURE.md"
  "CHANGELOG.md"
  "AGENTS.md"
  "docs/API.md"
  "docs/CONFIG.md"
  "docs/UPGRADING.md"
  "docs/DEV_SIGNING.md"
  "docs/BENCHMARKS.md"
)
doc_errors=0
for doc in "${REQUIRED_DOCS[@]}"; do
  if [[ ! -s "$doc" ]]; then
    echo "[MISSING_DOC] Required governance/living doc missing or empty: $doc" >&2
    doc_errors=$((doc_errors + 1))
  fi
done

if ! grep -q "MIT + No Capture" LICENSE || ! grep -q "1.1" LICENSE || ! grep -q "LicenseRef-MITNC-1.1" LICENSE; then
  echo "[LICENSE_DRIFT] LICENSE must declare MIT + No Capture License 1.1 (LicenseRef-MITNC-1.1)." >&2
  doc_errors=$((doc_errors + 1))
fi

if ! bash -n scripts/ci_guard.sh || ! bash -n scripts/xcode_test_gate.sh; then
  echo "[SCRIPT_SYNTAX] Shell syntax validation failed for CI scripts." >&2
  doc_errors=$((doc_errors + 1))
fi

if (( doc_errors > 0 )); then
  fail "Governance/living doc completeness or license/script baseline check failed ($doc_errors issue(s))."
else
  pass "All 13 governance & living docs present/non-empty, MITNC-1.1 baseline intact, and CI scripts syntax-clean."
fi

if (( failures > 0 )); then
  echo "CI guard finished with $failures failure(s)." >&2
  exit 1
fi

echo "All CI guard checks passed (0 violations)."
