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
expect fail 'no cluster on this machine' 'primary-facilitator kubectl without a cluster refuses' "$CLI" kubectl get nodes
FAKE=$PRIMARY_FACILITATOR_LOCAL_DIR/fake-bin; mkdir -p "$FAKE" "$PRIMARY_FACILITATOR_LOCAL_DIR/state"
printf '#!/bin/sh\necho "KUBECONFIG=$KUBECONFIG ARGS=$*"\n' >"$FAKE/kubectl"; chmod +x "$FAKE/kubectl"
touch "$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig"
expect 0 "KUBECONFIG=$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig ARGS=get nodes" \
  'primary-facilitator kubectl runs kubectl on this installation'"'"'s kubeconfig, whatever KUBECONFIG says' \
  env KUBECONFIG=/elsewhere PATH="$FAKE:$PATH" "$CLI" kubectl get nodes
expect fail 'drop --kubeconfig and --context' 'primary-facilitator kubectl refuses another context' \
  env PATH="$FAKE:$PATH" "$CLI" kubectl --context=other get nodes
rm "$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig"
expect 94 'no cluster has been set up' 'discover without a cluster is "not usable", exit 94' in_project discover
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 3500 6000 500 6000\n' >"$NODES"
export PRIMARY_FACILITATOR_NODES_FILE=$NODES
expect 94 'has no .primary-facilitator/project.conf' 'a project without a manifest is not usable' in_project discover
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
expect 94 'turns the facilitator off' 'enabled = 0 in the manifest opts the project out' in_project discover
mv "$M.bak" "$M"
# The routes of the cluster's own network: this machine, the primary, has one to every ready node
# but itself. kubectl, ip and curl are replaced: two ready test nodes and the primary, which is
# among the nodes asked for only when it takes test jobs, and as many routes as the file says.
NET=$PRIMARY_FACILITATOR_LOCAL_DIR/fake-net; mkdir -p "$NET"
cat >"$NET/kubectl" <<'F'
#!/bin/sh
node() { printf '{"metadata":{"name":"%s","labels":{"primary-facilitator/role":"%s"}},"spec":{},"status":{"conditions":[{"type":"Ready","status":"True"}]}}' "$1" "$2"; }
printf '{"items":['; node lab-host-a test; printf ','; node lab-host-b test
case "$*" in *'role in (test,primary)'*) printf ','; node lab-primary primary ;; esac
printf ']}\n'
F
cat >"$NET/ip" <<F
#!/bin/sh
case "\$*" in
  'route show dev flannel.1') i=0; while [ "\$i" -lt "\$(cat "$NET/routes")" ]; do i=\$((i + 1)); echo "10.42.\$i.0/24 via 10.42.\$i.0 onlink"; done ;;
esac
F
printf '#!/bin/sh\nexit 0\n' >"$NET/curl"
chmod +x "$NET/kubectl" "$NET/ip" "$NET/curl"
touch "$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig"
# on_primary SCHEDULABLE — discover as the primary of that cluster answers it.
on_primary() { (unset PRIMARY_FACILITATOR_NODES_FILE; cd "$CO" && PATH="$NET:$PATH" PRIMARY_SCHEDULABLE=$1 "$CLI" discover); }
echo 2 >"$NET/routes"
expect 0 '^usable$' 'a primary with a route to each test node is usable' on_primary 0
expect 0 '3 of 3 test nodes ready' 'a primary that takes test jobs is counted as ready' on_primary 1
expect 0 '^usable$' 'and is not among the nodes it needs a route to' on_primary 1
echo 1 >"$NET/routes"
expect 94 'lost its routes' 'a primary with a route missing is not usable' on_primary 0
expect 94 'lost its routes' 'also when it takes test jobs' on_primary 1
rm "$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig"
expect 0 '^1$' 'discover --field prints one value, with nothing to parse' in_project discover --field contract
in_project discover --field contract,usable,project.name,project.commits_from >"$OUT"
[ "$(tr '\n' ' ' <"$OUT")" = "1 true example-project pushed-ref " ] || fail "discover --field with several names: $(tr '\n' ' ' <"$OUT")"
ok 'discover --field prints several values one per line, a dotted name reaching into the answer'
WT=$PRIMARY_FACILITATOR_LOCAL_DIR/wt
git -C "$WT" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m 'only in the worktree'
mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/state/images" && echo 'primary-facilitator/example-project-runner:abc123' >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/images/example-project"
DIR=$WT expect 0 "PRIMARY_FACILITATOR_REF, value: \"$(git -C "$WT" rev-parse HEAD)\"" "a run from a linked worktree tests that worktree's commit, not the main checkout's" in_project run unit --dry-run
[ "$(git -C "$WT" rev-parse HEAD)" != "$(git -C "$CO" rev-parse HEAD)" ] || fail "the worktree and the main checkout are on the same commit; the test proves nothing"
echo change >"$WT/uncommitted-file"
DIR=$WT expect 0 'uncommitted changes; the run tests commit' 'a run from a tree with uncommitted changes says it tests the commit' in_project run unit --dry-run
rm "$WT/uncommitted-file"
[ "$(DIR=$WT in_project discover --field project.dirty)" = false ] || fail "discover does not report a clean tree"
ok 'discover reports whether the tree has uncommitted changes'
expect 0 '"stages"' 'capacity --json answers' in_project capacity --json
[ "$(json '[(s["name"], s["chosen"], s["queued"]) for s in d["stages"]]')" = "[('unit', 'default', False), ('integration', 'large', False)]" ] ||
  fail "capacity --json: wrong sizes chosen: $(json 'd["stages"]')"
[ "$(json '[s["runs_now"] for s in d["stages"]]')" = "[3, 1]" ] || fail "capacity --json: wrong runs_now: $(json '[s["runs_now"] for s in d["stages"]]')"
[ "$(json 'sorted(d["primary"])')" = "['cpus', 'cpus_idle', 'memory_mb', 'memory_mb_available']" ] || fail "capacity --json lacks the primary's own resources"
ok 'capacity --json names the size each stage would get, and what this machine has free'
expect 0 'integration .* size large' 'capacity prints a table for a person' in_project capacity
expect 0 '"asked"' 'capacity for a size answers before any stage has it' in_project capacity --json --cpus 3 --memory 6Gi
[ "$(json '(d["asked"]["cpu_m"], d["asked"]["memory_mb"])')" = "(3000, 6144)" ] || fail "capacity --cpus --memory: the size was read wrongly: $(json 'd["asked"]')"
[ "$(json 'sorted(d["asked"])')" = "['cpu_m', 'fits_ever', 'fits_now', 'memory_mb', 'nodes_ever', 'nodes_now']" ] || fail "capacity for a size lacks fields: $(json 'd["asked"]')"
expect 0 '(asked)' 'capacity for a size prints its line for a person' in_project capacity --cpus 500m --memory 512Mi
expect 95 'needs both --cpus and --memory' 'a size without memory is refused' in_project capacity --cpus 2
ok 'capacity answers for a size given on the call'
mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/state/images"
echo 'primary-facilitator/example-project-runner:abc123' >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/images/example-project"
expect 0 'stage unit of' 'primary-facilitator run --dry-run prints the job it would submit' in_project run unit --dry-run
grep -q "PRIMARY_FACILITATOR_REF, value: \"$(git -C "$CO" rev-parse HEAD)\"" "$OUT" || fail "the run does not test the current commit"
ok 'the run is for the commit of the directory it was started in'
# One verdict per stage and commit, as a program sees it.
SHA=$(git -C "$CO" rev-parse HEAD)
mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts/example-project/unit" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/runs/example-project"
KEY=$(printf '%s\n%s\n%s\n%s\n' 'primary-facilitator/example-project-runner:abc123' "$(sed -n 's/^stage\.unit\.command = //p' "$CO/.primary-facilitator/project.conf")" '' '' | cksum | cut -d' ' -f1)
printf 'run = unit-abc1234-0a0b0c\nkey = %s\nsize = small\nended = 2026-01-01T10:00:00Z\nfrom = primary\n' "$KEY" >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts/example-project/unit/$SHA"
: >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/runs/example-project/unit-abc1234-0a0b0c.log"
expect 0 '"reused": true' 'run --json answers from the run that passed, and says so' in_project run unit --json
grep -q '"run": "unit-abc1234-0a0b0c"' "$OUT" && grep -q '"verdict": "passed"' "$OUT" && grep -q '"exit_code": 0' "$OUT" || fail "the reused verdict is not the earlier run's"
ok 'the answer names the earlier run, passed, exit 0'
expect 0 'stage unit of' 'run --fresh starts a new run' in_project run unit --fresh --dry-run
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts"
# The profile a command hands to the scripts: one file per content, written whole, never
# rewritten. A command from another tree of the project, or one running at the same moment,
# cannot change what a run is reading.
P=$PRIMARY_FACILITATOR_LOCAL_DIR/state/profiles
rm -rf "$P"
in_project discover >/dev/null 2>&1 || true
[ "$(find "$P" -name 'example-project.*.conf' | wc -l | tr -d ' ')" = 1 ] || fail "a command did not leave exactly one profile for the manifest as it is"
FIRST=$(find "$P" -name 'example-project.*.conf')
cp "$FIRST" "$OUT.first"
printf 'stage.extra.command = make extra\nstage.extra.cpus = 1\nstage.extra.memory = 1Gi\n' >>"$CO/.primary-facilitator/project.conf"
in_project discover >/dev/null 2>&1 || true
[ "$(find "$P" -name 'example-project.*.conf' | wc -l | tr -d ' ')" = 2 ] || fail "a changed manifest did not get a profile of its own"
cmp -s "$FIRST" "$OUT.first" || fail "the profile of the manifest as it was has been rewritten"
ok 'a changed manifest gets a profile of its own, and the earlier one is left as it was'
# Many commands at once, while something reads: no reader ever finds a profile half written.
(for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do in_project discover >/dev/null 2>&1 & done; wait) &
bad=0; i=0
while [ "$i" -lt 300 ]; do
  for f in "$P"/example-project.*.conf; do grep -q '^stage.unit.command = ' "$f" 2>/dev/null || bad=$((bad + 1)); done
  i=$((i + 1))
done
wait
[ "$bad" = 0 ] || fail "a profile was read without the stage's command $bad time(s) while commands ran"
[ -z "$(find "$P" -name '*.partial')" ] || fail "a partly written profile was left behind"
ok 'commands running at once never leave a profile half written for a reader'
sed -i.bak '/^stage\.extra\./d' "$CO/.primary-facilitator/project.conf" && rm -f "$CO/.primary-facilitator/project.conf.bak"

# The level of this machine, set and shown by one command.
expect 0 'offload .*, from the ' 'policy says which level holds here and where it comes from' in_project policy
expect 0 'runs at offload busy' 'policy set offload sets the level of this machine' in_project policy set offload busy
expect 0 '^busy$' 'policy get offload prints it, for the helper' in_project policy get offload
expect 0 'offload busy, from this machine' 'and policy names this machine as its source' in_project policy
PRIMARY_FACILITATOR_OFFLOAD=off expect 0 'offload off, from this session' 'a level in the session comes first' in_project policy
expect 0 '"machine": "busy"' 'policy --json carries every source' in_project policy --json
expect any 'level of this machine .*busy' 'project audit names a level set for this machine' in_project project audit
expect 95 'usage: primary-facilitator policy set offload' 'an unknown level is refused' in_project policy set offload sometimes
expect 0 'no longer sets a level' 'policy set offload default gives the decision back to the manifest' in_project policy set offload default
[ -z "$(in_project policy get offload)" ] || fail "the level of this machine is still set"
ok 'and nothing is set afterwards'
expect 95 'names no changed_stages command' 'run --changed needs the project to say what a commit touches' in_project run --changed --dry-run
git -C "$CO" checkout -q -- . 2>/dev/null || true
sed -i.bak 's|^changed_stages =.*|changed_stages = printf "integration\\n"|' "$M" && rm -f "$M.bak"
git -C "$CO" add -A && git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -m manifest
expect 0 'run integration-' 'run --changed runs the stages the project names for this commit' in_project run --changed --dry-run
! grep -q 'run unit-' "$OUT" || fail "run --changed ran a stage the project did not name"
ok 'and no other stage'
sed -i.bak 's|^changed_stages =.*|changed_stages = true|' "$M" && rm -f "$M.bak"
expect 0 'nothing to run' 'run --changed with nothing to run says so and succeeds' in_project run --changed --dry-run
expect 95 'is not a commit here' 'a ref that is not a commit is a usage error, exit 95' in_project run unit --ref nonsense
expect 95 'usage: primary-facilitator run' 'run without a stage is a usage error, exit 95' in_project run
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
# status --json says what a run that has not started waits on, so a caller need not parse the scheduler's text.
W=$(python3 -c '
import importlib.machinery, importlib.util, sys, json
loader = importlib.machinery.SourceFileLoader("cli", sys.argv[1])
spec = importlib.util.spec_from_loader("cli", loader); cli = importlib.util.module_from_spec(spec); loader.exec_module(cli)
row = lambda state, detail: {"state": state, "detail": detail}
print(json.dumps([cli.waiting(row("pending", "0/4 nodes are available: 1 Insufficient memory, 3 Insufficient cpu.")),
                  cli.waiting(row("pending", "0/4 nodes are available: 1 Insufficient memory.")),
                  cli.waiting(row("pending", "0/4 nodes are available: 1 node(s) had untolerated taint")),
                  cli.waiting(row("running", "Insufficient cpu"))]))' "$CLI")
[ "$W" = '[["cpu,memory", "0/4 nodes are available: 1 Insufficient memory, 3 Insufficient cpu."], ["memory", "0/4 nodes are available: 1 Insufficient memory."], ["other", "0/4 nodes are available: 1 node(s) had untolerated taint"], [null, ""]]' ] ||
  fail "status --json: a pending run does not say what it waits on: $W"
ok 'status --json names what a pending run waits on: cpu, memory, both, or other; nothing for a run that started'
printf 'all %d checks passed\n' "$n"
