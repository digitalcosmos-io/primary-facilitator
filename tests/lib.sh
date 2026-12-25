# shellcheck shell=bash
# Shared by the tests. Sourced from the repository root. Every test works in a temporary
# local-configuration directory, never in config/local.
PRIMARY_FACILITATOR_LOCAL_DIR=$(mktemp -d)
export PRIMARY_FACILITATOR_LOCAL_DIR
# No test may find this machine's own endpoint file: a client would send the test to its primary.
export PRIMARY_FACILITATOR_ENDPOINT=$PRIMARY_FACILITATOR_LOCAL_DIR/no-endpoint.json
OUT=$PRIMARY_FACILITATOR_LOCAL_DIR/out
# end_followers — ends the followers the tool left running for this test's runs (keep_run), known by the
# test's own directory in their environment: without their cluster they had polled for ever.
end_followers() {
  local p
  for p in $(pgrep -f 'scripts/test.sh wait' 2>/dev/null || true); do
    ! tr '\0' '\n' 2>/dev/null <"/proc/$p/environ" | grep -qxF "PRIMARY_FACILITATOR_LOCAL_DIR=$PRIMARY_FACILITATOR_LOCAL_DIR" || kill "$p" 2>/dev/null || true
  done
}
trap 'end_followers; rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR"' EXIT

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
