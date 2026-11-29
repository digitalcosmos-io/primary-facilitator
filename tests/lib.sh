# shellcheck shell=bash
# Shared by the tests. Sourced from the repository root. Every test works in a temporary
# local-configuration directory, never in config/local.
PF_LOCAL_DIR=$(mktemp -d)
export PF_LOCAL_DIR
OUT=$PF_LOCAL_DIR/out
trap 'rm -rf "$PF_LOCAL_DIR"' EXIT

n=0
ok() { n=$((n + 1)); printf 'ok %d - %s\n' "$n" "$1"; }
fail() { printf 'not ok - %s\n' "$1"; [ ! -f "$OUT" ] || sed 's/^/    /' "$OUT"; exit 1; }
# expect RC PATTERN DESCRIPTION COMMAND… — the command must exit RC and print PATTERN.
expect() {
  local rc=$1 pattern=$2 what=$3 got=0
  shift 3
  "$@" >"$OUT" 2>&1 </dev/null || got=$?
  { [ "$rc" = any ] || [ "$got" = "$rc" ] || { [ "$rc" = fail ] && [ "$got" != 0 ]; }; } || fail "$what (exit $got)"
  grep -q -- "$pattern" "$OUT" || fail "$what (no '$pattern' in output)"
  ok "$what"
}
