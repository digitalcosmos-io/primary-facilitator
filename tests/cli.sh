#!/usr/bin/env bash
# Test of the primary-facilitator command against a throwaway project: discovery, the manifest, capacity, the
# shapes of contract 1, install and uninstall. No cluster is contacted.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
CLI=$PWD/bin/primary-facilitator
CO=$PRIMARY_FACILITATOR_LOCAL_DIR/example-project
NODES=$PRIMARY_FACILITATOR_LOCAL_DIR/nodes
json() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$OUT" "$1"; }
in_project() { (cd "${DIR:-$CO}" && "$CLI" "$@"); }

mkdir -p "$CO"
git -C "$CO" init -q -b main
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init

expect 0 'contract 1' 'primary-facilitator version names the contract' "$CLI" version
expect 3 'no cluster has been set up' 'discover without a cluster is "not usable", exit 3' in_project discover
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 3500 6000 500 6000\n' >"$NODES"
export PRIMARY_FACILITATOR_NODES_FILE=$NODES
expect 3 'has no .primary-facilitator/project.conf' 'a project without a manifest is not usable' in_project discover
expect 0 'wrote .*project.conf' 'primary-facilitator project init writes a manifest template into the project' in_project project init
M=$CO/.primary-facilitator/project.conf
grep -q '^name = example-project$' "$M" || fail "the manifest is not named after the project"
! grep -qE '^(checkout|quota_cpus|quota_memory) ' "$M" || fail "the manifest carries machine-local keys"
ok 'the manifest names the project and carries nothing local'
expect fail 'already exists' 'primary-facilitator project init refuses to overwrite' in_project project init
expect 0 '"usable": true' 'discover --json finds the project through its manifest' in_project discover --json
[ "$(json 'd["contract"], d["project"]["source"], d["project"]["name"], d["cluster"]["nodes_ready"]')" = "(1, 'manifest', 'example-project', 2)" ] ||
  fail "discover --json does not have the contract-1 shape"
ok 'discover --json has the contract-1 shape'
git -C "$CO" worktree add -q "$PRIMARY_FACILITATOR_LOCAL_DIR/wt" -b work/x
DIR=$PRIMARY_FACILITATOR_LOCAL_DIR/wt expect 0 'example-project' 'a worktree is recognised as its repository' in_project discover
sed -i.bak 's/^enabled = 1/enabled = 0/' "$M"
expect 3 'turns the facilitator off' 'enabled = 0 in the manifest opts the project out' in_project discover
mv "$M.bak" "$M"
expect 0 '"stages"' 'capacity --json answers' in_project capacity --json
[ "$(json '[(s["name"], s["chosen"], s["queued"]) for s in d["stages"]]')" = "[('unit', 'default', False), ('integration', 'large', False)]" ] ||
  fail "capacity --json: wrong sizes chosen: $(json 'd["stages"]')"
[ "$(json '[s["runs_now"] for s in d["stages"]]')" = "[3, 1]" ] || fail "capacity --json: wrong runs_now: $(json '[s["runs_now"] for s in d["stages"]]')"
[ "$(json 'sorted(d["primary"])')" = "['cpus', 'cpus_idle', 'memory_mb', 'memory_mb_available']" ] || fail "capacity --json lacks the primary's own resources"
ok 'capacity --json names the size each stage would get, and what this machine has free'
expect 0 'integration .* size large' 'capacity prints a table for a person' in_project capacity
mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/state/images"
echo 'primary-facilitator/example-project-runner:abc123' >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/images/example-project"
expect 0 'stage unit of' 'primary-facilitator run --dry-run prints the job it would submit' in_project run unit --dry-run
grep -q "PRIMARY_FACILITATOR_REF, value: \"$(git -C "$CO" rev-parse HEAD)\"" "$OUT" || fail "the run does not test the current commit"
ok 'the run is for the commit of the directory it was started in'
expect fail 'is not a commit here' 'primary-facilitator run refuses a ref that is not a commit' in_project run unit --ref nonsense
expect fail 'usage: primary-facilitator run' 'primary-facilitator run without a stage explains itself' in_project run
(cd "$PRIMARY_FACILITATOR_LOCAL_DIR" && expect fail 'not inside a git repository' 'primary-facilitator capacity outside a project explains itself' "$CLI" capacity)
n=$((n + 1))
B=$PRIMARY_FACILITATOR_LOCAL_DIR/bin
export BIN_DIR=$B XDG_CONFIG_HOME=$PRIMARY_FACILITATOR_LOCAL_DIR/xdg
expect 0 'installed' 'primary-install-cli links the command and writes the discovery file' make -s primary-install-cli
[ "$("$B/primary-facilitator" version)" = "$("$CLI" version)" ] || fail "the installed command does not run this installation"
[ "$("$B/pf" version)" = "$("$CLI" version)" ] || fail "the short alias does not run this installation"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["contract"] == 1 and d["command"].endswith("/primary-facilitator")' "$XDG_CONFIG_HOME/primary-facilitator/endpoint.json" ||
  fail "the discovery file is not valid"
ok 'the installed command and its alias work, and the discovery file names the command'
expect 0 'removed' 'primary-uninstall-cli removes both' make -s primary-uninstall-cli
[ ! -e "$B/primary-facilitator" ] && [ ! -e "$B/pf" ] && [ ! -e "$XDG_CONFIG_HOME/primary-facilitator/endpoint.json" ] || fail "uninstall left something behind"
ok 'nothing is left after uninstall'
printf 'all %d checks passed\n' "$n"
