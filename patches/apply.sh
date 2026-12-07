#!/bin/bash
# Replay all loong64 patches on top of the current (possibly newly merged upstream) tree.
#
# Three patch fates, all automatic (CI is the arbiter, not this script):
#   1. upstream bumped the dependency past our patch -> Cargo ignores the stale
#      vendor patch on its own (warning, not error); the build decides.
#   2. upstream applied the same fix -> `git apply --reverse` succeeds -> auto-skip
#      (the patch has retired itself).
#   3. upstream rewrote the same lines into a third form -> neither forward nor
#      reverse applies. In --soft mode (used by sync-upstream) we SKIP it and let
#      the CI build decide: green means the patch is obsolete, red means a human
#      needs to look. Only --strict (manual) mode fails here.
#
# Usage:
#   bash patches/apply.sh              # strict: fail on an unappliable patch
#   bash patches/apply.sh --soft       # sync mode: skip unappliable patches, report them
#   bash patches/apply.sh --check      # dry-run: verify every patch still applies
set -euo pipefail

cd "$(dirname "$0")/.."
MODE=strict
[ "${1:-}" = "--soft" ] && MODE=soft
[ "${1:-}" = "--check" ] && MODE=check

fail=0
retired=0
REPORT="$PWD/.patch-status"
: > "$REPORT"

record() { echo "$1" >> "$REPORT"; }

apply_patch() {
  local p="$1"
  # Fate 2: upstream already has our change -> the patch reverse-applies cleanly.
  if git apply --check --reverse "$p" >/dev/null 2>&1; then
    echo "  [retired] upstream already fixed: $p"
    record "RETIRED $p"
    retired=$((retired+1))
    return 0
  fi
  # Fate 1/3: try forward.
  if git apply --check "$p" >/dev/null 2>&1; then
    if [ "$MODE" = check ]; then
      echo "  [ok]      applies cleanly: $p"
    else
      git apply "$p"
      echo "  [applied] $p"
      record "APPLIED $p"
    fi
    return 0
  fi
  # Neither forward nor reverse: upstream rewrote the lines (fate 3).
  if [ "$MODE" = soft ]; then
    echo "  [skip]    cannot apply, leaving to CI: $p" >&2
    record "SKIPPED $p"
    return 0
  fi
  echo "  [FAIL]    cannot apply $p (upstream rewrote it)" >&2
  git apply --check "$p" 2>&1 >&2 || true
  fail=1
}

echo "==> Replaying loong64 patches (mode=$MODE)"

# 1. nix 0.26 vendoring is structural (vendor/ + Cargo.toml [patch.crates-io] +
#    Cargo.lock). It is committed directly into the tree, not replayed.
#    Cargo itself disables a stale vendor patch when upstream moves past 0.26
#    ("patch was not used" warning, build still succeeds) -- so this is never fatal.
if [ ! -f vendor/nix-0.26/src/sys/ioctl/linux.rs ]; then
  # Vendor dir gone: either we dropped it on purpose (upstream nix >= 0.27 covers
  # loongarch64) or the tree is damaged. Both are fine for replay purposes.
  echo "  [skip]    vendor/nix-0.26 absent"
  record "SKIPPED nix-vendor (dir absent)"
elif ! grep -q 'loongarch64' vendor/nix-0.26/src/sys/ioctl/linux.rs; then
  echo "  [FAIL]    vendor/nix-0.26 exists but lost the loongarch64 consts" >&2
  record "DAMAGED nix-vendor"
  fail=1
else
  # Vendor dir intact. The Cargo.toml entry can be lost when a sync conflict
  # resolution takes upstream's Cargo.toml wholesale — restore it idempotently.
  if grep -q 'nix = { path = "vendor/nix-0.26" }' Cargo.toml; then
    echo "  [ok]      vendor/nix-0.26 wired in Cargo.toml (Cargo auto-retires it if nix > 0.26)"
    record "PRESENT nix-vendor"
  elif [ "$MODE" = soft ]; then
    python3 - <<'PYIN'
s = open('Cargo.toml').read()
entry = '# LoongArch: nix 0.26 (via zbus) predates loongarch64 ioctl consts.\nnix = { path = "vendor/nix-0.26" }\n'
if '[patch.crates-io]' in s and 'vendor/nix-0.26' not in s:
    s = s.replace('[patch.crates-io]\n', '[patch.crates-io]\n' + entry, 1)
    open('Cargo.toml', 'w').write(s)
    print('restored nix vendor patch entry in Cargo.toml')
PYIN
    if grep -q 'vendor/nix-0.26' Cargo.toml; then
      echo "  [restored] Cargo.toml nix vendor entry"
      record "RESTORED nix-vendor-entry"
    else
      echo "  [FAIL]    could not restore Cargo.toml nix vendor entry" >&2
      record "DAMAGED nix-vendor-entry"
      fail=1
    fi
  else
    echo "  [FAIL]    Cargo.toml lost the nix vendor entry (strict mode)" >&2
    record "DAMAGED nix-vendor-entry"
    fail=1
  fi
fi

# 2. build.py flutter build dir arch mapping
apply_patch patches/buildpy-loong64.patch

# 3. Flutter 3.45 theme API rename (DialogThemeData/TabBarThemeData)
apply_patch patches/flutter345-theme.patch

if [ "$fail" -ne 0 ]; then
  echo "::error::a loong64 patch cannot be applied in strict mode. Re-run with --soft to let CI decide, or update the patch." >&2
  exit 1
fi
echo "==> loong64 patches done (retired=$retired). Status in $REPORT"
