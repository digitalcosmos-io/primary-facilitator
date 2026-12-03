#!/usr/bin/env bash
# Test of the consumer kit: the helper's own suite (the one a project copies with it), the make
# fragment in a throwaway project, and that the kit agrees with this repository.
# shellcheck disable=SC2016  # make syntax written into a throwaway Makefile
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
KIT=$PWD/consumer
SYS=/usr/bin:/bin

"$KIT/test-primary-facilitator.sh" >"$OUT" 2>&1 || fail "the helper's own suite failed"
n=$(sed -n 's/^all \([0-9]*\) checks passed$/\1/p' "$OUT")
[ -n "$n" ] || fail "the helper's own suite did not report"
printf "the helper's own suite: %s checks passed\n" "$n"

# The make fragment, in a throwaway project, with and without a usable installation.
P=$PRIMARY_FACILITATOR_LOCAL_DIR/project
BIN=$PRIMARY_FACILITATOR_LOCAL_DIR/bin
mkdir -p "$P/tools/primary-facilitator" "$BIN"
git init -q "$P"
cp "$KIT/primary-facilitator.sh" "$KIT/primary-facilitator.mk" "$P/tools/primary-facilitator/"
printf 'include tools/primary-facilitator/primary-facilitator.mk\nverify-unit:\n\t@$(call on-primary-facilitator,unit,echo make-local-run)\n' >"$P/Makefile"
git -C "$P" add -A && git -C "$P" -c user.name=t -c user.email=t@example.invalid commit -q -m one
expect 0 'make-local-run' 'the make fragment runs the local command when nothing is usable' env PATH="$SYS" make -s -C "$P" verify-unit
printf '#!/bin/sh\ncase "$1" in discover) printf "1\\ntrue\\n\\n" ;; run) echo unit-abc1234-0f0f0f ;; wait) echo "stub followed $2" ;; esac\n' >"$BIN/primary-facilitator"
chmod 755 "$BIN/primary-facilitator"
expect 0 'stub followed unit-abc1234-0f0f0f' 'the make fragment runs the stage on the cluster when usable' env PATH="$BIN:$SYS" make -s -C "$P" verify-unit
! grep -vE '^\s*(#|$)' "$KIT/primary-facilitator.mk" | grep -E '^[A-Za-z_-]+ *[:?]?=' | grep -vE '^(PRIMARY_FACILITATOR_|on-primary-facilitator)' >/dev/null ||
  fail "the make fragment defines a name that does not carry the project's name"
ok "every name the make fragment defines carries the project's name"

# The kit agrees with this repository.
[ "$("$KIT/primary-facilitator.sh" version)" = "primary-facilitator.sh $(cat VERSION) (contract $(sed -n 's/^CONTRACT = //p' bin/primary-facilitator))" ] ||
  fail "the helper's version or contract differs from this repository's"
ok "the helper carries this repository's version and contract number"
for code in 94 95; do grep -q "= $code\$" bin/primary-facilitator && grep -q "=$code\$" "$KIT/primary-facilitator.sh" || fail "exit code $code is not shared by the command and the helper"; done
ok 'the helper and the command use the same exit codes for "not usable" and "used wrongly"'
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$KIT/okf-node.jsonld" || fail "the graph-node snippet is not valid JSON"
ok 'the graph-node snippet parses'
printf 'all %d checks passed\n' "$n"
