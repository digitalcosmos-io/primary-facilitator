#!/usr/bin/env bash
# Test of `stop`: a session stops its own runs and no other, a stopped run is never a verdict, a run
# submitted again is followed by whoever followed the first, and a run nobody follows any more is
# collected. The cluster is a small program that keeps jobs as files and answers what test.sh asks.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
unset CLAUDE_CODE_SESSION_ID PRIMARY_FACILITATOR_RUNNER_ID PRIMARY_FACILITATOR_CLIENT PRIMARY_FACILITATOR_SESSION
REPO=$PWD
T=${PRIMARY_FACILITATOR_LOCAL_DIR:?}
CLI=$PWD/bin/primary-facilitator
CO=$T/example-project
export K=$T/cluster PRIMARY_FACILITATOR_NODES_FILE=$T/nodes FOLLOW_LOOK_SECONDS=1 PRIMARY_FACILITATOR_WAITING=0
STATE=$T/state
mkdir -p "$K" "$CO" "$T/bin" "$STATE/images" "$T/projects"
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 5000 6300 5000 6300\n' >"$PRIMARY_FACILITATOR_NODES_FILE"
echo secret >"$STATE/kubeconfig"
echo primary-facilitator/example-project-runner:abc123 >"$STATE/images/example-project"

cat >"$T/bin/kubectl" <<'F'
#!/usr/bin/env python3
# One file per job in $K: its fields as JSON. phase is set by the test (echo Running >….phase).
import json, os, re, sys, time
K = os.environ["K"]
a = sys.argv[1:]
line = " ".join(a)
if os.environ.get("ASKED"): open(os.environ["ASKED"], "a").write("asked\n")
def jobs(ns):
    out = []
    for n in sorted(os.listdir(K)):
        if n.startswith(".") or n.endswith(".phase"): continue
        try: j = json.load(open(os.path.join(K, n)))
        except (OSError, ValueError): continue
        try: j["phase"] = open(os.path.join(K, n + ".phase")).read().strip()
        except OSError: j["phase"] = "Pending"
        if j["ns"] == ns: out.append(j)
    return out
def drop(n):
    for e in ("", ".phase"):
        try: os.remove(os.path.join(K, n + e))
        except OSError: pass
def missing(n):
    sys.stderr.write(f'Error from server (NotFound): jobs.batch "{n}" not found\n')
    sys.exit(1)
if os.path.exists(os.path.join(K, ".down")): sys.exit(1)
ns = a[a.index("-n") + 1] if "-n" in a else ""
if "apply" in a:
    y = sys.stdin.read()
    if os.path.exists(os.path.join(K, ".refuse")): sys.exit(1)
    g = lambda k: (re.search(r"primary-facilitator/" + k + r': "?([^",}]*)"?', y) or [None, ""])[1]
    name = re.search(r"^  name: (.*)$", y, re.M)[1]
    j = {"name": name, "ns": re.search(r"^  namespace: (.*)$", y, re.M)[1], "created": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
         "priority": re.search(r"priorityClassName: (.*)", y)[1],
         **{k: g(k) for k in ("group", "client", "session", "branch", "stage", "size", "ref", "pipeline-run")}}
    with open(os.path.join(K, "." + name), "w") as f: json.dump(j, f)
    os.rename(os.path.join(K, "." + name), os.path.join(K, name))
    sys.exit(0)
sel = dict(p.split("=") for p in a[a.index("-l") + 1].split(",") if "=" in p) if "-l" in a else {}
sel = {k.replace("primary-facilitator/", ""): v for k, v in sel.items()}
mine = [j for j in jobs(ns) if sel.get("group", j["group"]) == j["group"] and sel.get("run", j["name"]) == j["name"]]
word = a[a.index("get") + 1] if "get" in a else a[a.index("delete") + 1] if "delete" in a else ""
if "delete" in a:
    if word == "job":
        for j in mine if "-l" in a else [j for j in jobs(ns) if j["name"] == a[a.index("job") + 1]]:
            drop(j["name"]); print(f'job.batch "{j["name"]}" deleted')
    sys.exit(0)
if "logs" in a:
    n = next(x for x in a if x.endswith("-pod"))[:-4]
    while "-f" in a and any(j["name"] == n and j["phase"] == "Running" for j in jobs(ns)): time.sleep(0.2)
    sys.exit(0)
if word == "jobs":
    for j in mine:
        ended = j["phase"] in ("Succeeded", "Failed")
        if "nodeSelector" in line:
            print("|".join([j["name"], j["group"] or j["name"], j["client"], j["session"], j["priority"], j["stage"], j["created"], j["ref"],
                            j["branch"], j["pipeline-run"], "", "1" if ended else ""]))
        elif "priorityClassName" in line: print(j["name"], j["priority"], j["branch"] or "-", j["session"] or "-", j["size"] or "-", j["client"] or "-", "registry/image:abc123")
        elif "if not (or" in line: print("" if ended else j["name"], end=" ")
        else: print(j["name"])
elif word == "job":
    n = a[a.index("job") + 1]
    j = next((j for j in jobs(ns) if j["name"] == n), None)
    if not j: missing(n)
    if "succeeded" in line: print(n + "|" + ("1" if j["phase"] in ("Succeeded", "Failed") else ""), end="")
    elif "initContainers" in line: print(f'{j["stage"]}|{j["size"]}|1+|1Gi+|{j["created"]}')
    elif "primary-facilitator/ref" in line: print(f'{j["stage"]}|{j["size"]}|{j["ref"]}')
    elif "go-template" in line: print(j["stage"])
    elif "containers[?" in line: print(j["size"], "registry/image:abc123", j["client"], end="")
    elif "-o name" in line: print("job.batch/" + n)
elif word == "pods":
    if "nodeName" in line and "creationTimestamp" in line and "go-template" in line:
        for j in mine: print(f'{j["name"]}|{j["stage"]}|{j["phase"]}|{"-" if j["phase"] == "Pending" else "lab-host-a"}|{j["created"]}|||')
    elif "go-template" in line and "status.phase" in line:
        for j in mine: print(f'{j["name"]}|{j["phase"]}')
    elif "nodeName" in line: print("lab-host-a" if mine and mine[0]["phase"] != "Pending" else "", end="")
    elif mine: print(mine[-1]["name"] + "-pod", end="")
elif word == "pod":
    n = a[a.index("pod") + 1][:-4]
    j = next((j for j in jobs(ns) if j["name"] == n), None)
    if not j: missing(n)
    if "{.status.phase}" in line: print(j["phase"], end="")
    elif "go-template" in line: print(f'lab-host-a|{j["stage"]}|{j["size"]}|1+|1Gi+|{j["created"]}|{j["created"]}|{j["created"]}')
    elif "exitCode" in line: print(0 if j["phase"] == "Succeeded" else 1, end="")
    elif "nodeName" in line: print("lab-host-a", end="")
elif word == "nodes" and "json" in a:
    print(json.dumps({"items": [{"metadata": {"name": "lab-host-a", "labels": {"primary-facilitator/role": "test"}}, "spec": {},
                                 "status": {"conditions": [{"type": "Ready", "status": "True"}]}}]}))
F
chmod +x "$T/bin/kubectl"
export PATH=$T/bin:$PATH

git -C "$CO" init -q -b main
mkdir -p "$CO/.primary-facilitator"
cat >"$CO/.primary-facilitator/project.conf" <<'F'
name = example-project
repository = https://example.invalid/example-org/example-project.git
stage.suite.command = make suite
stage.suite.size.small.cpus = 4
stage.suite.size.small.memory = 6Gi
stage.suite.size.large.cpus = 4
stage.suite.size.large.memory = 10Gi
stage.lint.command = make lint
stage.lint.cpus = 1
stage.lint.memory = 1Gi
stage.cut.command = make cut
stage.cut.cpus = 1
stage.cut.memory = 1Gi
stage.cut.shards = 2
F
git -C "$CO" add -A
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -m init
P=$T/projects/example-project.conf
{ cat "$CO/.primary-facilitator/project.conf"; echo "checkout = $CO"; } >"$P"
export PRIMARY_FACILITATOR_PROFILE=$P
MARKS=$STATE/cancelled/example-project

# as SESSION COMMAND… — a request of that session from the client lab-client (FROM_CLIENT).
FROM_CLIENT=lab-client
as() { local s=$1; shift; env PRIMARY_FACILITATOR_CLIENT="$FROM_CLIENT" PRIMARY_FACILITATOR_SESSION="$s" PRIMARY_FACILITATOR_BRANCH=work/x "$@"; }
submit() {
  local s=$1 f=$T/submitted
  shift
  : >"$f"
  as "$s" env WAIT=0 PRIMARY_FACILITATOR_RESULT_FILE="$f" "$@" scripts/test.sh run >"$OUT" 2>&1 || fail "a run could not be submitted"
  tail -n 1 "$f" | cut -f1
}
stop() { local s=$1; shift; as "$s" env "$@" scripts/test.sh stop; }
live() { find "$K" -maxdepth 1 -type f ! -name '.*' ! -name '*.phase' -name "$1" | wc -l | tr -d ' '; }
until_true() { for _ in $(seq 1 100); do ! "$@" >/dev/null 2>&1 || return 0; sleep 0.2; done; return 1; }
gone() { [ ! -e "$K/$1" ]; }

# Whose a run is.
R=$(submit session-a STAGE=suite SIZE=large PRIORITY=land)
grep -q '"session": "session-a"' "$K/$R" && grep -q '"branch": "work/x"' "$K/$R" && grep -q '"client": "lab-client"' "$K/$R" ||
  fail "the run does not carry who started it: $(cat "$K/$R")"
ok 'a run records the machine, the session and the branch it was started from'
expect 0 "^$R .* land .* work/x .* session-a" 'status names priority, branch and session' as session-a scripts/test.sh status
expect 0 "^$R  *suite  *large  *pending .* abc123  *lab-client  *land " 'status names size, image and machine' as session-a scripts/test.sh status
# The table asks the cluster as often for many runs as for one.
ASKED=$T/asked-1 as session-a scripts/test.sh status >/dev/null
for n in 1 2 3; do sed "s/$R/many-$n/g" "$K/$R" >"$K/many-$n"; done
ASKED=$T/asked-4 as session-a scripts/test.sh status >"$OUT"
[ "$(grep -c '^many-' "$OUT")" = 3 ] || fail "status does not list the added runs: $(cat "$OUT")"
[ -s "$T/asked-1" ] && [ "$(wc -l <"$T/asked-1")" = "$(wc -l <"$T/asked-4")" ] ||
  fail "status asked the cluster $(wc -l <"$T/asked-1") times for one run and $(wc -l <"$T/asked-4") for four"
rm "$K"/many-*
ok 'status asks the cluster no more often for four runs than for one'
expect 1 "refused: $R: it was started by session session-a on lab-client, as a landing run, and this is session session-b" \
  "another session's run is refused, and its owner named" stop session-b RUN="$R"
FROM_CLIENT=lab-other
expect 1 'this is session session-a on lab-other' 'the same session name on another machine is refused' stop session-a RUN="$R"
FROM_CLIENT=lab-client
expect 1 'this call names no session' 'a caller without a session is refused' stop '' RUN="$R"
# Another project's run is there on the same cluster, and is not reached from this project.
sed 's/"ns": "primary-facilitator-example-project"/"ns": "primary-facilitator-example-other"/; s/"name": "[^"]*"/"name": "suite-0000000-000000"/' "$K/$R" >"$K/suite-0000000-000000"
expect 1 'has no such run on the cluster' 'a run of another project is refused' stop session-a RUN=suite-0000000-000000
[ -e "$K/suite-0000000-000000" ] || fail "the other project's run was stopped"
rm -f "${K:?}/suite-0000000-000000"
expect 0 "stop $R (stage suite, pending)" 'DRY_RUN says what would be stopped' stop session-a RUN="$R" DRY_RUN=1
[ -e "$K/$R" ] && [ ! -e "$MARKS/$R" ] || fail "a refusal or DRY_RUN changed something"
ok 'neither a refusal nor DRY_RUN changes anything'
U=$(submit '' STAGE=lint)
expect 1 'it has no recorded session' 'a run with no recorded starter is refused, not guessed' stop session-a RUN="$U"
expect 1 'it has no recorded session' 'also to a caller without a session' stop '' RUN="$U"
rm -f "${K:?}/${U:?}"
sed 's/"pipeline-run": ""/"pipeline-run": "p-1"/; s/"name": "[^"]*"/"name": "suite-1111111-111111"/' "$K/$R" >"$K/suite-1111111-111111"
expect 1 'stage of pipeline run p-1' "a pipeline's stage is left to pipeline cancel" stop session-a RUN=suite-1111111-111111
rm -f "${K:?}/suite-1111111-111111"
: >"$K/.down"
expect fail 'did not answer: nothing was stopped' 'a cluster that does not answer is not read as a run gone' stop session-a RUN="$R"
rm -f "${K:?}/.down"

# A stopped run is no verdict: to its follower, to a later wait, in status, in the record.
as session-a env RUN="$R" scripts/test.sh wait >"$T/wait.out" 2>&1 & W=$!
until_true test -d "$STATE/followers/example-project/$R" || fail "the follower did not start"
expect 0 "\[$R\] stopped (suite, it was pending)" 'the session that started a run stops it' stop session-a RUN="$R" REASON='too large
for any free node'
gone "$R" || fail "the job is still there"
rc=0; wait "$W" || rc=$?
[ "$rc" = 97 ] && grep -q "\[$R\] stopped by lab-client at .* (too large for any free node): not a verdict" "$T/wait.out" && ! grep -q FAILED "$T/wait.out" ||
  { cat "$T/wait.out"; fail "the follower did not end with 97 (it was $rc)"; }
ok 'its follower ends with 97, says who and why, and calls nothing failed'
expect 97 'STOPPED' 'a wait after the job is gone ends with 97 too' as session-a env RUN="$R" scripts/test.sh wait
expect 0 "^$R .* stopped .* session-a .*stopped by lab-client at .*too large" 'status lists it as stopped, with who and why' as session-a scripts/test.sh status
! grep -q FAILED "$OUT" || fail "status called a stopped run failed"
until_true grep -q "$(printf '%s\tsuite\tlarge\t.*\tstopped\t' "$R")" "$STATE/benchmarks/example-project/runs.tsv" || fail "the record does not say stopped"
ok 'the record keeps it as stopped'
expect 1 'stopped or cancelled already' 'stopping it again says so' stop session-a RUN="$R"
N=$(submit session-a STAGE=suite SIZE=large)
[ "$N" != "$R" ] && [ -e "$K/$N" ] || fail "a later run of the stage and commit was answered with the stopped one"
ok 'a later run of the same stage and commit starts anew'

# Submitted again at another size; whoever followed the first follows the second to its verdict.
: >"$T/joined"
as session-a env STAGE=suite PRIMARY_FACILITATOR_RESULT_FILE="$T/joined" scripts/test.sh run >"$T/run.out" 2>&1 & J=$!
as session-a env RUN="$N" scripts/test.sh wait >"$T/wait.out" 2>&1 & W=$!
until_true grep -q "joined" "$T/run.out" && until_true test -d "$STATE/followers/example-project/$N" || fail "the followers did not start"
: >"$K/.refuse"
expect 1 'the cluster did not accept its replacement' 'a replacement the cluster refuses leaves the run as it was' stop session-a RUN="$N" REQUEUE=1 SIZE=small
rm -f "${K:?}/.refuse"
[ -e "$K/$N" ] && [ ! -e "$MARKS/$N" ] || fail "the run was touched"
expect 1 "no size 'huge'" 'a size the stage does not have changes nothing' stop session-a RUN="$N" REQUEUE=1 SIZE=huge
[ -e "$K/$N" ] || fail "the run was touched"
as session-a env RUN="$N" REQUEUE=1 SIZE=small scripts/test.sh stop >"$OUT" 2>&1 & S1=$!
as session-a env RUN="$N" REQUEUE=1 SIZE=small scripts/test.sh stop >"$T/second.out" 2>&1 & S2=$!
a=0 b=0; wait "$S1" || a=$?; wait "$S2" || b=$?
[ $((a + b)) = 1 ] && [ "$(live 'suite-*')" = 1 ] || { cat "$T/second.out"; fail "two requests at once: exits $a and $b, $(live 'suite-*') live runs"; }
ok 'stopped and submitted again by two requests at once, exactly one run lives'
M=$(basename "$(find "$K" -name 'suite-*' ! -name '*.phase')")
[ "$M" != "$N" ] && grep -q '"size": "small"' "$K/$M" && grep -q '"session": "session-a"' "$K/$M" && grep -q '"branch": "work/x"' "$K/$M" ||
  fail "the replacement is not the same run at the size asked for"
ok 'the replacement has the size asked for and the same owner'
echo Running >"$K/$M.phase"
until_true grep -q "\[$M\] on lab-host-a" "$T/wait.out" || { cat "$T/wait.out"; fail "wait did not move to the replacement"; }
until_true grep -q "\[$M\] on lab-host-a" "$T/run.out" || { cat "$T/run.out"; fail "run did not move to the replacement"; }
echo Succeeded >"$K/$M.phase"
a=0 b=0; wait "$W" || a=$?; wait "$J" || b=$?
[ "$a$b" = 00 ] && grep -q "\[$M\] PASSED" "$T/wait.out" && grep -q "\[$M\] PASSED" "$T/run.out" ||
  { cat "$T/wait.out" "$T/run.out"; fail "the followers did not end with the replacement's verdict ($a, $b)"; }
[ "$(cut -f1,4,8 "$T/joined")" = "$(printf '%s\tsmall\t0' "$M")" ] || fail "the answer of run is not about the replacement: $(cat "$T/joined")"
ok 'wait and run both follow the replacement and end with its verdict'
expect 0 "submitted again as $M" 'a wait for the first run is answered by the second' as session-a env RUN="$N" scripts/test.sh wait
expect 0 'verdict reused' "the replacement's pass answers the next request" as session-a env STAGE=suite scripts/test.sh run
expect 1 'has ended' 'a run that has ended is not stopped' stop session-a RUN="$M"
rm -f "${K:?}"/suite-*

# A run cut into shards is one run.
C=$(submit session-a STAGE=cut)
[ "$(live 'cut-*')" = 2 ] || fail "expected two shards"
echo Running >"$K/$C-s1.phase"
expect 0 "\[$C\] stopped (cut, it was running)" 'all shards of a run are stopped, and submitted again' stop session-a RUN="$C" REQUEUE=1
[ "$(live 'cut-*')" = 2 ] && gone "$C-s1" && gone "$C-s2" || fail "the shards were not replaced one for one"
D=$(sed -n 's/^next \([^ ]*\)-s1 .*/\1/p' "$MARKS/$C-s1")
echo Succeeded | tee "$K/$D-s1.phase" >"$K/$D-s2.phase"
expect 0 "\[$D\] PASSED, all 2 shards" 'a wait for the first follows the shards that replaced it' as session-a env RUN="$C" scripts/test.sh wait
rm -f "${K:?}"/cut-*

# Everything a session left behind.
A1=$(submit session-a STAGE=lint FRESH=1)
A2=$(submit session-a STAGE=suite FRESH=1)
B1=$(submit session-b STAGE=lint FRESH=1)
echo Running >"$K/$A1.phase"
expect 0 'nothing to stop' '--mine keeps to runs older than asked' stop session-a MINE=1 OLDER_THAN=5
expect 0 "\[$A2\] stopped" '--mine with a state stops the runs in it' stop session-a MINE=1 STOP_STATE=pending
gone "$A2" && [ -e "$K/$A1" ] && [ -e "$K/$B1" ] || fail "--mine --state pending stopped something else"
expect 0 "\[$A1\] stopped" '--mine stops what is left' stop session-a MINE=1
gone "$A1" && [ -e "$K/$B1" ] || fail "--mine touched another session's run"
ok "and never another session's run"
expect 1 'names no session' '--mine needs a session' stop '' MINE=1
rm -f "${K:?}"/lint-*

# The collector: a run that waits and that nobody follows any more.
export ABANDONED_MINUTES=1 ABANDONED_UNIT_SECONDS=2
L=$(submit session-a STAGE=lint FRESH=1)
sleep 4
[ -e "$K/$L" ] || fail "a run submitted and left was collected"
ok 'a run submitted and left, never followed, is not collected'
as session-a env RUN="$L" scripts/test.sh wait >"$T/wait.out" 2>&1 &
until_true test -d "$STATE/followers/example-project/$L" || fail "the follower did not start"
# The follower itself, from its record: $! may be a shell around it, which dies alone.
W=$(ls "$STATE/followers/example-project/$L")
sleep 5
[ -e "$K/$L" ] || fail "a run somebody follows was collected"
ok 'nor one somebody follows'
kill -9 "$W"
until_true gone "$L" || { cat "$STATE/keepers/example-project/$L.log"; fail "an abandoned run was not collected"; }
expect 97 'followed by nobody' 'once its follower is gone it is stopped, and says why' as session-a env RUN="$L" scripts/test.sh wait
L=$(submit session-a STAGE=lint FRESH=1)
as session-a env RUN="$L" scripts/test.sh wait >"$T/wait.out" 2>&1 &
until_true test -d "$STATE/followers/example-project/$L" || fail "the follower did not start"
W=$(ls "$STATE/followers/example-project/$L")
echo Running >"$K/$L.phase"
until_true grep -q 'on lab-host-a' "$STATE/keepers/example-project/$L.log" || fail "the primary's follower did not see it start"
kill -9 "$W"
sleep 5
[ -e "$K/$L" ] || fail "a run that had started was collected"
ok 'a run that has started is never collected'
echo Succeeded >"$K/$L.phase"
# Replaced: a newer commit of the branch, containing this one, is being tested instead.
export ABANDONED_MINUTES=100 REPLACED_MINUTES=1
SRC=$STATE/sources/example-project
[ ! -e "$SRC" ] || fail "the test expected no repository of the project yet"
git init -q "$SRC"
followed_then_left() { # RUN: follows it, then kills the follower
  as session-a env RUN="$1" scripts/test.sh wait >"$T/wait.out" 2>&1 &
  until_true test -d "$STATE/followers/example-project/$1" || fail "the follower did not start"
  kill -9 "$(ls "$STATE/followers/example-project/$1")"
}
commit() { git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "$1"; git -C "$SRC" fetch -q "$CO" "+HEAD:refs/primary-facilitator/$2"; }
OLD=$(submit session-a STAGE=lint FRESH=1)
FIRST=$(git -C "$CO" rev-parse HEAD)
followed_then_left "$OLD"
git -C "$CO" checkout -q --orphan aside
commit unrelated aside
SIDE=$(submit session-a STAGE=lint FRESH=1)
sleep 5
[ -e "$K/$OLD" ] || fail "a run was called replaced by a commit that does not contain it"
ok 'a run of the same branch whose commit does not contain it replaces nothing'
git -C "$CO" checkout -q -f main
commit newer newer
[ "$(git -C "$CO" rev-parse HEAD^)" = "$FIRST" ] || fail "the newer commit is not a child of the first"
OTHER=$(PRIMARY_FACILITATOR_WAITING=0 FROM_CLIENT=other-client submit session-a STAGE=lint FRESH=1)
sleep 4
[ -e "$K/$OLD" ] || fail "a run was called replaced by another machine's"
ok "nor does another machine's run of the newer commit"
NEW=$(submit session-a STAGE=lint FRESH=1)
until_true gone "$OLD" || { cat "$STATE/keepers/example-project/$OLD.log"; fail "a replaced run was not collected"; }
expect 97 "$NEW tests a newer commit" 'a replaced run nobody follows is stopped sooner, and names the run in its place' as session-a env RUN="$OLD" scripts/test.sh wait
[ -e "$K/$NEW" ] && [ -e "$K/$SIDE" ] && [ -e "$K/$OTHER" ] || fail "more than the replaced run was stopped"
ok 'and only it: the newer run stays'
unset REPLACED_MINUTES
for L in "$SIDE" "$OTHER" "$NEW"; do echo Succeeded >"$K/$L.phase"; done
# As it was before: the tests below make this repository themselves and expect the first commit.
git -C "$CO" reset -q --hard "$FIRST"
rm -rf "${SRC:?}"
echo Succeeded >"$K/$L.phase"
unset ABANDONED_MINUTES ABANDONED_UNIT_SECONDS
rm -f "${K:?}"/lint-*

# Through the command, from a client, and through the kit.
CLIENT=$T/client/endpoint.json
PRIMARY_SIDE=$PRIMARY_FACILITATOR_ENDPOINT
mkdir -p "$T/client"
printf '{"command": "%s", "contract": 1, "remote": "agent@primary.invalid", "client": "lab-client"}\n' "$CLI" >"$CLIENT"
cat >"$T/fake-ssh" <<F
#!/bin/sh
for last; do :; done
unset PRIMARY_FACILITATOR_RUNNER_ID CLAUDE_CODE_SESSION_ID PRIMARY_FACILITATOR_PROFILE
SSH_ORIGINAL_COMMAND="\$last" PRIMARY_FACILITATOR_ENDPOINT="$PRIMARY_SIDE" exec "$CLI" serve lab-client
F
chmod +x "$T/fake-ssh"
# The commit the client sent, as discover or run would have left it on the primary.
mkdir -p "$STATE/sources"
git clone -q "$CO" "$STATE/sources/example-project"
git -C "$STATE/sources/example-project" update-ref refs/primary-facilitator/lab-client HEAD
cat >"$T/bin/primary-facilitator" <<F
#!/bin/sh
PRIMARY_FACILITATOR_ENDPOINT="$CLIENT" PRIMARY_FACILITATOR_SSH="$T/fake-ssh" exec "$CLI" "\$@"
F
chmod +x "$T/bin/primary-facilitator"
client() { local s=$1; shift; (cd "$CO" && env -u PRIMARY_FACILITATOR_PROFILE PRIMARY_FACILITATOR_RUNNER_ID="$s" "$@"); }
R=$(submit session-a STAGE=lint FRESH=1)
expect 1 'only the session that started a run may stop it' "a client's other session is refused" client session-b primary-facilitator stop "$R"
expect 95 'said by the command itself' 'a client cannot name another session on the command line' client session-b primary-facilitator stop "$R" --session session-a
expect 95 'usage: primary-facilitator stop' 'a wrong call is a usage error, 95' client session-a primary-facilitator stop
expect 95 'stop knows no --force' 'no flag overrides the ownership' client session-b primary-facilitator stop "$R" --force
! client session-b primary-facilitator stop "$R" --json >"$T/json" 2>/dev/null || fail "a refusal exited 0"
python3 -c 'import json,sys; a=json.load(open(sys.argv[1])); assert a["stopped"] == [] and a["refused"][0]["run"] == sys.argv[2], a' "$T/json" "$R" || fail "the refusal is not in the JSON"
ok 'a refusal is said in JSON too'
client session-a bash "$REPO/consumer/primary-facilitator.sh" stop "$R" --json --reason 'a "quoted" reason' >"$T/json" 2>"$OUT" || fail "the kit's stop failed"
python3 -c 'import json,sys; a=json.load(open(sys.argv[1])); assert a["stopped"] == [{"run": sys.argv[2], "stage": "lint", "was": "pending", "replaced_by": None}], a' "$T/json" "$R" ||
  fail "the answer in JSON is wrong: $(cat "$T/json")"
gone "$R" || fail "the run is still there"
ok "the kit passes stop through, a client's session reaches the primary, and the answer is data"
expect 97 'a "quoted" reason' 'wait on a client ends with 97' client session-a primary-facilitator wait "$R"
printf 'all %d checks passed\n' "$n"
