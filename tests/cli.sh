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
expect 0 '^1$' 'discover --field prints one value, with nothing to parse' in_project discover --field contract
in_project discover --field contract,usable,project.name,project.commits_from >"$OUT"
[ "$(tr '\n' ' ' <"$OUT")" = "1 true example-project primary " ] || fail "discover --field with several names: $(tr '\n' ' ' <"$OUT")"
ok 'discover --field prints several values one per line, a dotted name reaching into the answer'
WT=$PRIMARY_FACILITATOR_LOCAL_DIR/wt
git -C "$WT" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m 'only in the worktree'
mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/state/images" && echo 'primary-facilitator/example-project-runner:abc123' >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/images/example-project"
DIR=$WT expect 0 "PRIMARY_FACILITATOR_REF, value: \"$(git -C "$WT" rev-parse HEAD)\"" "a run from a linked worktree tests that worktree's commit, not the main checkout's" in_project run unit --dry-run
[ "$(git -C "$WT" rev-parse HEAD)" != "$(git -C "$CO" rev-parse HEAD)" ] || fail "the worktree and the main checkout are on the same commit; the test proves nothing"
echo change >"$WT/uncommitted-file"
DIR=$WT expect 0 'uncommitted changes; the run tests commit' 'a run from a tree with uncommitted changes says it tests the commit' in_project run unit --dry-run
rm "$WT/uncommitted-file"
# Where a stage runs belongs to the lab: the local overlay's node_label wins over the manifest's.
mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/projects"
OV=$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf
printf 'checkout = %s\nstage.unit.node_label = primary-facilitator/role=test\n' "$CO" >"$OV"
echo 'stage.unit.node_label = disk=fast' >>"$M"
in_project run unit --dry-run >"$OUT" 2>&1 || true
grep -q 'primary-facilitator/role: "test"' "$OUT" || fail "the overlay's stage.unit.node_label does not place the job"
! grep -q 'disk: "fast"' "$OUT" || fail "the manifest's node_label wins over the overlay's"
[ "$(grep -c 'primary-facilitator/role:' "$OUT")" -le 1 ] || fail "the job's nodeSelector names the role key twice"
ok "the local overlay's stage node_label places the job, over the manifest's, the role key once"
sed -i.bak '/^stage.unit.node_label/d' "$M"; rm -f "$OV" "$M.bak"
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
# Capacity a stage leaves idle whatever is free: a node none of its sizes fits, and the primary
# when it takes test jobs but not this one.
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 1500 3000 1500 3000\n' >"$NODES"
expect 0 'integration never runs on lab-host-b: its smallest size (small, 2 CPU / 4Gi) is more than the node offers (1.5 CPU / 2.9Gi)' \
  'capacity names the node no size of a stage fits' in_project capacity
in_project capacity --json >"$OUT"
[ "$(json '[(s["name"], s["never_on"]) for s in d["stages"]]')" = "[('unit', [{'node': 'lab-host-b', 'why': 'size'}]), ('integration', [{'node': 'lab-host-b', 'why': 'size'}])]" ] ||
  fail "capacity --json: wrong never_on: $(json '[(s["name"], s["never_on"]) for s in d["stages"]]')"
ok 'capacity --json carries the nodes a stage can never use, and why'
expect any 'WARN  *node left idle  *integration never runs on lab-host-b' 'project audit warns of a node no size of a stage fits' in_project project audit
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 3500 6000 500 6000\n' >"$NODES"
in_project capacity --json >"$OUT"
[ "$(json '[s["never_on"] for s in d["stages"]], d["primary"].get("node")')" = "([[], []], None)" ] || fail "capacity --json names a node as never used although every stage fits it"
ok 'capacity --json names no node when every stage fits every node'
# A node that carries the operator's limit on runs with their own Docker daemon, all of them
# held: a stage with its own daemon gets no run there now, one without is not affected.
printf 'lab-host-a 7000 13000 7000 13000 1 0\nlab-host-b 3500 6000 500 6000 1 1\n' >"$NODES"
in_project capacity --json >"$OUT"
[ "$(json '[(s["name"], s["runs_now"], s["queued"]) for s in d["stages"]]')" = "[('unit', 3, False), ('integration', 0, True)]" ] ||
  fail "capacity does not count the docker-runs a stage with its own Docker daemon needs: $(json '[(s["name"], s["runs_now"], s["queued"]) for s in d["stages"]]')"
ok 'capacity counts the docker-runs a stage with its own Docker daemon needs, and only for such a stage'
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 3500 6000 500 6000\n' >"$NODES"
PRIMARY_SCHEDULABLE=1 PRIMARY_FACILITATOR_PRIMARY_NODE=lab-host-a in_project capacity --json >"$OUT"
[ "$(json '[(s["name"], s["never_on"], s["chosen"]) for s in d["stages"]], d["primary"]["node"]')" = "([('unit', [], 'default'), ('integration', [{'node': 'lab-host-a', 'why': 'primary'}], 'small')], 'lab-host-a')" ] ||
  fail "capacity --json with a primary that takes tests: $(json '[(s["name"], s["never_on"], s["chosen"]) for s in d["stages"]], d["primary"]')"
ok 'capacity --json names the primary as a node, closed to a stage that starts containers and not counted for it'
PRIMARY_SCHEDULABLE=1 PRIMARY_FACILITATOR_PRIMARY_NODE=lab-host-a expect 0 'it takes runs as lab-host-a, above' \
  'capacity does not call a primary that takes runs "not for runs"' in_project capacity
grep -q 'integration never runs on lab-host-a: it starts containers' "$OUT" || fail "capacity does not say the primary is closed to a stage that starts containers"
ok 'capacity says the primary is closed to a stage that starts containers'
PRIMARY_FACILITATOR_SERVED=1 expect 0 '^(the primary) ' 'asked from a client, capacity calls the primary by its name, not "this machine"' in_project capacity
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
# Routes on the cluster's network are counted against the ready nodes other than the primary,
# which has none to itself (met: with the primary taking jobs, discover said "lost its routes"
# of a cluster that worked, and a project's stages ran locally).
R=$(python3 -c '
import importlib.machinery, importlib.util, sys, json, types
loader = importlib.machinery.SourceFileLoader("cli", sys.argv[1])
spec = importlib.util.spec_from_loader("cli", loader); cli = importlib.util.module_from_spec(spec); loader.exec_module(cli)
node = lambda role, ready="True", taints=None: {"metadata": {"labels": {"primary-facilitator/role": role}},
    "spec": {"taints": taints or []}, "status": {"conditions": [{"type": "Ready", "status": ready}]}}
cli.os.environ.pop("PRIMARY_FACILITATOR_NODES_FILE", None)
items = [node("primary"), node("test"), node("test")]
closed = [node("primary", taints=[{"key": "CriticalAddonsOnly"}]), node("test"), node("test", ready="False")]
two_routes = "10.42.1.0/24 via 10.42.1.0 dev flannel.1 onlink\n10.42.3.0/24 via 10.42.3.0 dev flannel.1 onlink\n"
cli.subprocess = types.SimpleNamespace(run=lambda *a, **k: types.SimpleNamespace(returncode=0, stdout=two_routes))
print(json.dumps([cli.ready_nodes(items), cli.ready_nodes(closed), cli.routes_lost(cli.ready_nodes(items)[1]), cli.routes_lost(3)]))' "$CLI")
[ "$R" = '[[3, 2], [1, 1], false, true]' ] || fail "routes are not counted against the nodes other than the primary: $R"
ok 'a primary that takes jobs is not counted among the nodes it needs a route to'
# discover as a whole, on a cluster of a primary and two test nodes, in each shape the primary can
# be in: it is usable unless a route to a test node is really gone. (The count of routes broke
# once the primary took jobs, and no test asked discover with the primary among the nodes.)
TMPD=$(mktemp -d)
D=$(python3 -c '
import importlib.machinery, importlib.util, sys, json, types, os
loader = importlib.machinery.SourceFileLoader("cli", sys.argv[1])
spec = importlib.util.spec_from_loader("cli", loader); cli = importlib.util.module_from_spec(spec); loader.exec_module(cli)
cli.os.environ.pop("PRIMARY_FACILITATOR_NODES_FILE", None); cli.os.environ.pop("PRIMARY_SCHEDULABLE", None)
tmp = sys.argv[2]; cli.STATE = os.path.join(tmp, "state"); cli.LOCAL = tmp
os.makedirs(cli.STATE, exist_ok=True); open(os.path.join(cli.STATE, "kubeconfig"), "w").close()
def node(role, taints=None):
    return {"metadata": {"labels": {"primary-facilitator/role": role}}, "spec": {"taints": taints or []},
            "status": {"conditions": [{"type": "Ready", "status": "True"}]}}
def shape(schedulable, primary_taints, routes):
    open(os.path.join(tmp, "cluster.conf"), "w").write(f"primary_schedulable = {schedulable}\n")
    def run(args, **kw):
        out = ""
        if args[0] == "kubectl":
            sel = args[args.index("-l") + 1]
            items = ([node("primary", primary_taints)] if "(test,primary)" in sel else []) + [node("test"), node("test")]
            out = json.dumps({"items": items})
        elif args[:3] == ["ip", "route", "show"]:
            out = "".join(f"10.42.{i}.0/24 via 10.42.{i}.0 dev flannel.1 onlink\n" for i in range(1, routes + 1))
        return types.SimpleNamespace(returncode=0, stdout=out)
    cli.subprocess = types.SimpleNamespace(run=run, DEVNULL=None)
    a = cli.discovery(types.SimpleNamespace(tree=None, unusable=""))
    return [a["cluster"]["nodes_ready"], a["usable"], a["reason"][:40]]
taint = [{"key": "CriticalAddonsOnly", "effect": "NoExecute"}]
print(json.dumps([shape(1, None, 2), shape(1, taint, 2), shape(1, None, 1), shape(0, None, 2)]))' "$CLI" "$TMPD")
rm -rf "$TMPD"
[ "$D" = '[[3, true, ""], [2, true, ""], [3, false, "this machine has lost its routes to the "], [2, true, ""]]' ] ||
  fail "discover does not judge each shape of the primary right: $D"
ok 'discover is usable with the primary taking jobs, still closed, or apart, and not with a route really lost'
# Credentials that ended are named as the reason, not "the cluster does not answer".
printf '#!/bin/sh\necho "error: You must be logged in to the server (Unauthorized)" >&2; exit 1\n' >"$FAKE/kubectl"
KEPT=$(cat "$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig" 2>/dev/null || true)
echo old >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig"
expect 94 "refuses this machine's credentials.*make cluster-init renews them" 'discover names credentials that ended' env -u PRIMARY_FACILITATOR_NODES_FILE PATH="$FAKE:$PATH" sh -c 'cd "$1" && "$2" discover' - "$CO" "$CLI"
# A project is prepared again for a cluster formed anew, and only then; the image is handed back.
python3 - "$CLI" "$PRIMARY_FACILITATOR_LOCAL_DIR/state" <<'PY' || fail "a project is not prepared once per cluster"
import importlib.machinery, importlib.util, os, sys, types
loader = importlib.machinery.SourceFileLoader("cli", sys.argv[1])
cli = importlib.util.module_from_spec(importlib.util.spec_from_loader("cli", loader)); loader.exec_module(cli)
cli.STATE = state = os.path.join(sys.argv[2], "ensure-test")
os.makedirs(os.path.join(state, "images"))
open(os.path.join(state, "images", "p"), "w").write("image:1\n")
ran = []
cli.subprocess = types.SimpleNamespace(DEVNULL=None, run=lambda args, **k: (ran.append(args[1:]), types.SimpleNamespace(returncode=0))[1])
project = types.SimpleNamespace(name="p", env=lambda: {}, digest=lambda: "d")
def syncs(cluster):
    ran.clear()
    open(os.path.join(state, "kubeconfig"), "w").write(cluster)
    assert cli.ensure(project, True) == "image:1"
    return sum(1 for a in ran if a == ["sync"])
assert [syncs("one"), syncs("one"), syncs("two"), syncs("two")] == [1, 0, 1, 0]
PY
ok 'a project is prepared again for a cluster formed anew, and only then'
if [ -n "$KEPT" ]; then printf '%s\n' "$KEPT" >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig"; else rm -f "$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig"; fi
# The manifest `project init` writes can run as it is: a usable name, nothing of the template's example,
# and no user name or token of the clone's address, since the file is committed.
ODD=$PRIMARY_FACILITATOR_LOCAL_DIR/My_App
git init -q -b main "$ODD"
git -C "$ODD" remote add origin https://someone:PRETEND-TOKEN@code.invalid/someone/my-app.git
in_odd() { (cd "$ODD" && "$CLI" "$@"); }
(cd "$ODD" && "$CLI" project init >/dev/null)
git -C "$ODD" add -A && git -C "$ODD" -c user.name=t -c user.email=t@example.invalid commit -q -m init
M=$ODD/.primary-facilitator/project.conf
grep -q '^name = my-app$' "$M" && grep -q '^repository = https://code.invalid/someone/my-app.git$' "$M" || fail "the new manifest does not name this project: $(grep -E '^(name|repository)' "$M")"
! grep -q 'PRETEND-TOKEN' "$M" || fail "the token of the clone's address was written into the manifest"
! grep -q '^secret_file' "$M" || fail "the new manifest names a secret file nobody has"
ok 'a new manifest names this project, and carries no token and no example secret'
echo primary-facilitator/my-app-runner:abc123 >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/images/my-app"
expect 0 'git://source.primary-facilitator-my-app.svc' 'and its first stage can be submitted as it is' in_odd run unit --dry-run
sed 's/^pipeline_source = .*/pipeline_source = pushed-ref/; s|^repository = .*|repository = https://github.com/example-org/example-project.git|' "$M" >"$M.new" && mv "$M.new" "$M"
expect 94 "still the template's example" 'discover says when the repository is still the example' in_odd discover
sed 's/^name = .*/name = My_App/' "$M" >"$M.new" && mv "$M.new" "$M"
expect 94 "name 'My_App' cannot be used" 'and when the name cannot be used' in_odd discover
printf 'all %d checks passed\n' "$n"
