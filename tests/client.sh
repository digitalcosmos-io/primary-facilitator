#!/usr/bin/env bash
# Test of operator machines as clients: the key line on the primary, the client's settings, a
# command passed to the primary with its commit, what serve refuses, restore, sessions.
# The SSH connection is replaced by a script that runs the primary's side in this process tree.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
T=$PRIMARY_FACILITATOR_LOCAL_DIR
CLI=$PWD/bin/primary-facilitator
CO=$T/example-project
export PRIMARY_FACILITATOR_AUTHORIZED_KEYS=$T/authorized_keys
export PRIMARY_FACILITATOR_NODES_FILE=$T/nodes
printf 'lab-host-a 7000 13000 7000 13000\n' >"$PRIMARY_FACILITATOR_NODES_FILE"
CLIENT=$T/client-home/endpoint.json
PRIMARY_SIDE=$PRIMARY_FACILITATOR_ENDPOINT

# What ssh would do: the last argument is the command the client asked for; the primary's key
# line turns it into "serve <client>" with the request in SSH_ORIGINAL_COMMAND.
cat >"$T/fake-ssh" <<F
#!/bin/sh
for last; do :; done
SSH_ORIGINAL_COMMAND="\$last" PRIMARY_FACILITATOR_ENDPOINT="$PRIMARY_SIDE" exec "$CLI" serve lab-client
F
chmod +x "$T/fake-ssh"
as_client() { (cd "$CO" && PRIMARY_FACILITATOR_ENDPOINT=$CLIENT PRIMARY_FACILITATOR_SSH=$T/fake-ssh "$CLI" "$@"); }
serve() { SSH_ORIGINAL_COMMAND=$1 "$CLI" serve lab-client; }

mkdir -p "$CO"
git -C "$CO" init -q -b main
(cd "$CO" && "$CLI" project init >/dev/null)
git -C "$CO" add -A
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -m init
REF=$(git -C "$CO" rev-parse HEAD)

KEYLINE='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleExampleExampleExampleExampleExampleExa lab-client'
expect fail 'usage: make client-add' 'client-add needs the key' make -s client-add NAME=lab-client
expect fail 'not a public SSH key' 'client-add refuses what is not a public key' make -s client-add NAME=lab-client CLIENT_KEY='hello'
expect 0 'restrict,command=' 'client-add DRY_RUN shows the restricted line and writes nothing' make -s client-add NAME=lab-client CLIENT_KEY="$KEYLINE" DRY_RUN=1
[ ! -e "$PRIMARY_FACILITATOR_AUTHORIZED_KEYS" ] || fail "DRY_RUN wrote the key"
ok 'DRY_RUN writes nothing'
expect 0 'client lab-client may now use' 'client-add lets a client in' make -s client-add NAME=lab-client CLIENT_KEY="$KEYLINE"
grep -q "^restrict,command=\"$PWD/bin/primary-facilitator serve lab-client\" ssh-ed25519 .* primary-facilitator-client:lab-client\$" "$PRIMARY_FACILITATOR_AUTHORIZED_KEYS" ||
  fail "the key is not restricted to the serve command"
ok "the client's key can only start the serve command"
expect fail 'a client named lab-client exists' 'a second client of the same name is refused' make -s client-add NAME=lab-client CLIENT_KEY="$KEYLINE"
expect 0 '^lab-client ' 'client-list shows the client' make -s client-list

expect 0 "make client-add NAME=lab-client CLIENT_KEY='ssh-ed25519 " 'client init creates a key and says what to run on the primary' \
  env PRIMARY_FACILITATOR_ENDPOINT="$CLIENT" BIN_DIR="$T/bin" "$CLI" client init agent@primary.invalid --name lab-client
grep -q '"remote": "agent@primary.invalid"' "$CLIENT" && [ -L "$T/bin/primary-facilitator" ] || fail "the client's settings or command link are missing"
ok 'the client records its primary and links the command'

expect 0 '^usable$' 'discover from a client is answered by the primary' as_client discover
grep -q 'project: example-project (manifest)' "$OUT" || fail "the primary did not read the project from the commit the client sent"
ok "the primary reads the project's manifest from the commit the client sent"
[ "$(git -C "$T/state/sources/example-project" rev-parse refs/primary-facilitator/lab-client)" = "$REF" ] || fail "the commit did not reach the primary"
ok 'the commit travels to the primary with the request; no code host is involved'
# The project's own pre-push hook is for its code host: here it would run at every question.
mkdir -p "$T/hooks"
printf '#!/bin/sh\ntouch "%s"\nexit 1\n' "$T/hook-ran" >"$T/hooks/pre-push"
chmod +x "$T/hooks/pre-push"
git -C "$CO" config core.hooksPath "$T/hooks"
git -C "$T/state/sources/example-project" update-ref -d refs/primary-facilitator/lab-client
expect 0 '^usable$' "a project's pre-push hook does not stand between a client and its primary" as_client discover
[ ! -e "$T/hook-ran" ] || fail "sending the commit to the primary ran the project's pre-push hook"
ok 'nor is it run'
git -C "$CO" config --unset core.hooksPath
mkdir -p "$T/state/images"
echo 'primary-facilitator/example-project-runner:abc123' >"$T/state/images/example-project"
expect 0 'primary-facilitator/client: "lab-client"' 'a run from a client is submitted by the primary and carries the client name' as_client run unit --dry-run
grep -q "name: PRIMARY_FACILITATOR_REF, value: \"$REF\"" "$OUT" || fail "the run does not test the commit the client is on"
ok "the run tests the client's commit"
[ -z "$(find "$T/state/sources" -maxdepth 1 -name 'example-project-*')" ] || fail "a served request left its tree behind"
ok 'a served request leaves no tree behind'
! grep -q 'recorded with no session' "$OUT" || fail "a run that names its branch was called an older client's"
expect 0 'no session and no branch, so `stop` will refuse it. If lab-client' 'a run from a client too old to say its session is told so' serve "primary-facilitator example-project $REF run unit --dry-run"
expect fail 'works on the primary only' 'a client cannot ask for --on-primary' as_client run unit --on-primary

# A client's stack: the actions it may ask for, and one connection of stack open carried as the
# input and output of stack connect to the forward the primary keeps.
expect fail 'a client may ask for' 'serve refuses stack prune from a client' serve "primary-facilitator example-project $REF stack prune"
# The verbs the primary's messages list are the ones it serves.
served=$(sed -n 's/^SERVED_COMMANDS = (\(.*\))$/\1/p' bin/primary-facilitator | tr -d '" ' | tr ',' ' ')
[ -n "$served" ] || fail "SERVED_COMMANDS could not be read"
for v in $served; do
  grep -q "may now use this primary's cluster: .*\b$v\b" scripts/client.sh || fail "client-add does not name $v among what a client may ask for"
  grep -q "from a project here use primary-facilitator .*\b$v\b" scripts/lib/common.sh || fail "the message on a client does not name $v"
done
ok 'the messages that list what a client may ask for list every verb the primary serves'
serve "primary-facilitator example-project $REF queue" >"$OUT" 2>&1 || true
! grep -q 'a client may ask for' "$OUT" || fail "a client may not ask for the queue: $(cat "$OUT")"
ok 'a client may ask for the queue, which only reads'

expect fail 'is not open' 'stack connect to a port that is not open is refused' serve "primary-facilitator example-project $REF stack connect 8080"
python3 -c '
import socket, sys
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(1); print(s.getsockname()[1], flush=True)
c, _ = s.accept(); data = b""
while not data.endswith(b"\n"):
    data += c.recv(100)
c.sendall(b"echo:" + data); c.close()' >"$T/echo-port" &
ECHO=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/echo-port" ] && break; sleep 0.2; done
mkdir -p "$T/state/stack-forwards"
printf '{"8080": %s}' "$(cat "$T/echo-port")" >"$T/state/stack-forwards/example-project.lab-client.json"
printf 'hello\n' | serve "primary-facilitator example-project $REF stack connect 8080" >"$OUT" 2>&1 || true
wait "$ECHO" || true
grep -q '^echo:hello$' "$OUT" || fail "stack connect did not carry the connection to the stack's port"
ok "stack connect carries one connection of a client's stack open to the stack's forwarded port"
rm -f "$T/state/stack-forwards/example-project.lab-client.json"

# The connection to the primary never takes the caller's input: an ssh that read the terminal
# would stop a background job at the first key, and eat the input of a script's next command.
cat >"$T/fake-ssh-reading" <<F
#!/bin/sh
for last; do :; done
case "\$last" in git-receive-pack*) ;; *) cat >"$T/input-seen" ;; esac
SSH_ORIGINAL_COMMAND="\$last" PRIMARY_FACILITATOR_ENDPOINT="$PRIMARY_SIDE" exec "$CLI" serve lab-client
F
chmod +x "$T/fake-ssh-reading"
typed() { (cd "$CO" && printf 'typed by the operator\n' | PRIMARY_FACILITATOR_ENDPOINT=$CLIENT PRIMARY_FACILITATOR_SSH=$T/fake-ssh-reading "$CLI" "$@"); }
expect 0 '^usable$' 'a command from a client works with input waiting on the terminal' typed discover
[ -f "$T/input-seen" ] && [ ! -s "$T/input-seen" ] || fail "the connection to the primary read the caller's input"
ok "the connection to the primary is given no input of the caller's"

# One source repository per project, whoever asks: a run on the primary puts its commit in the
# sources a client's commit arrives in, and the preparation of the cluster does not depend on which
# of the two asked last (else the source service is pointed back and forth under running jobs).
facts() { # DIR — "digest" of the project there, after publishing HEAD when it is not served
  (cd "$1" && python3 -c '
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("cli", sys.argv[1])
spec = importlib.util.spec_from_loader("cli", loader); cli = importlib.util.module_from_spec(spec); loader.exec_module(cli)
project = cli.Project(); project.publish(cli.git("rev-parse", "HEAD")); print(project.digest())' "$CLI")
}
grep -q '^pipeline_source = primary$' "$CO/.primary-facilitator/project.conf" || fail "a new manifest does not fetch from the primary"
echo '# source on the primary' >>"$CO/.primary-facilitator/project.conf"
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -am 'source on the primary'
HERE=$(facts "$CO")
[ "$(git -C "$T/state/sources/example-project" rev-parse refs/primary-facilitator/primary)" = "$(git -C "$CO" rev-parse HEAD)" ] ||
  fail "a run on the primary did not put its commit into the project's sources"
git -C "$T/state/sources/example-project" rev-parse -q --verify refs/heads/main >/dev/null || fail "the primary's branches are not in the sources"
ok "a run on the primary puts its commit and branches into the project's sources"
# Legs of a pipeline and clients publish at the same moment: every one of them must get its commit in
# (git alone fails all but one with "failed to update ref" when pushes meet on a ref's lock).
for i in 1 2 3 4 5 6 7 8; do facts "$CO" >"$T/publish.$i" 2>&1 & done
wait
for i in 1 2 3 4 5 6 7 8; do
  grep -qE '^[0-9a-f]{16}$' "$T/publish.$i" || { cp "$T/publish.$i" "$OUT"; fail "publishing the same commit eight at a time: one failed"; }
done
ok "publishing into the project's sources eight at a time: every one succeeds"
# A push killed half-way leaves a lock file in the sources, and every later push of that ref is
# refused: doctor names it and says how to clear it.
STALE=$T/state/sources/example-project/.git/refs/heads/main.lock
: >"$STALE" && touch -t 202001010000 "$STALE"
(cd "$CO" && "$CLI" doctor) >"$OUT" 2>&1 || true
grep -q 'FAIL  sources of example-project: a push is refused while refs/heads/main.lock stands' "$OUT" || fail "doctor did not name a stale lock in the sources"
rm -f "$STALE"
(cd "$CO" && "$CLI" doctor) >"$OUT" 2>&1 || true
grep -q 'ok    sources of example-project: takes a push' "$OUT" || fail "doctor did not say the sources take a push"
ok "doctor says whether each project's sources take a push, and names a lock left by a killed one"
SERVED_TREE=$T/state/sources/example-project-served
git -C "$T/state/sources/example-project" worktree add -q --detach "$SERVED_TREE" refs/primary-facilitator/primary
THERE=$(PRIMARY_FACILITATOR_SERVED=1 facts "$SERVED_TREE")
git -C "$T/state/sources/example-project" worktree remove --force "$SERVED_TREE"
[ -n "$HERE" ] && [ "$HERE" = "$THERE" ] || fail "a client's run and a run on the primary prepare the cluster differently ($HERE / $THERE)"
ok "a client's run and a run on the primary need no new preparation of the cluster"

# run --changed: the project's listing runs on the client, where the working tree is; the primary
# is asked for the stages it names.
expect fail 'names no changed_stages command' 'run --changed from a client needs the manifest to name a listing' as_client run --changed --dry-run
sed -i.bak 's/^changed_stages =.*/changed_stages = cat .changed/' "$CO/.primary-facilitator/project.conf"
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -am listing
REF=$(git -C "$CO" rev-parse HEAD)
echo unit >"$CO/.changed"
expect 0 "stage unit of ${REF:0:12}" 'run --changed from a client runs the listing here and the stages on the primary' as_client run --changed --dry-run
! grep -q 'stage integration' "$OUT" || fail "a stage the listing did not name was run"
ok 'only the stages the listing names are run'
: >"$CO/.changed"
expect 0 'nothing to run' 'run --changed from a client with no stage touched asks the primary for nothing' as_client run --changed
expect fail 'no stage' 'a stage the project does not have is refused by the primary' as_client run --stages nope --dry-run
expect fail 'a client may ask for' 'serve still refuses --changed itself' serve "primary-facilitator example-project $REF run --changed"
rm -f "$CO/.changed"

# A limit on the runs one client may have at once. The cluster is replaced by a kubectl that
# answers with as many active runs as the file says.
mkdir -p "$T/fake-bin"
# One line per active job, group|name, as the real query prints them: N runs of one job each, or
# the lines of a file when the test writes them (a run cut into shards).
cat >"$T/fake-bin/kubectl" <<F
#!/bin/sh
echo "\$*" >"$T/kubectl-args"
if [ -f "$T/active-jobs" ]; then cat "$T/active-jobs"; exit 0; fi
i=0; while [ "\$i" -lt "\$(cat "$T/active-runs")" ]; do i=\$((i + 1)); echo "|unit-\$i"; done
F
chmod +x "$T/fake-bin/kubectl"
echo cluster >"$T/state/kubeconfig"
limited() { PATH=$T/fake-bin:$PATH as_client "$@"; }
echo 2 >"$T/active-runs"
expect 0 'kind: Job' 'without a limit a client with runs on the cluster may start another' limited run unit --dry-run
expect fail 'usage: make client-limit' 'client-limit needs a number' make -s client-limit NAME=lab-client
expect fail 'MAX_RUNS must be a number' 'client-limit refuses what is not a number' make -s client-limit NAME=lab-client MAX_RUNS=many
expect fail 'no client named' 'client-limit refuses a client that does not exist' make -s client-limit NAME=nobody MAX_RUNS=1
expect 0 'at most 2 run(s) at once' 'client-limit records the limit' make -s client-limit NAME=lab-client MAX_RUNS=2
grep -q '^client.lab-client.max_runs = 2$' "$T/cluster.conf" || fail "the limit is not in the configuration file"
ok 'the limit is a line of the configuration file'
expect 94 'already has 2 run(s) on the cluster and its limit is 2' 'a run beyond the limit is answered not usable, so the project runs it locally' limited run unit --dry-run
expect 0 '^usable$' 'a client at its limit can still ask what is there' limited discover
echo 1 >"$T/active-runs"
expect 0 'kind: Job' 'below the limit the run is accepted' limited run unit --dry-run
expect 0 'lab-client  *ssh-ed25519  *1  *2  ' 'client-list shows the runs now and the limit' env PATH="$T/fake-bin:$PATH" make -s client-list
grep -q 'primary-facilitator/client=lab-client,primary-facilitator/part=run' "$T/kubectl-args" || fail "client-list counts what is not a run (a kept stack): $(cat "$T/kubectl-args")"
ok 'client-list counts runs, not a stack the client keeps'
# One run cut into four shards, three of them still going, beside one run of one job: two runs.
printf 'unit-a-1|unit-a-1-s1\nunit-a-1|unit-a-1-s2\nunit-a-1|unit-a-1-s4\n|lint-b-2\n' >"$T/active-jobs"
expect 0 'lab-client  *ssh-ed25519  *2  *2  ' 'client-list counts a run cut into shards once' env PATH="$T/fake-bin:$PATH" make -s client-list
expect 94 'already has 2 run(s) on the cluster and its limit is 2' 'the limit counts a run cut into shards once' limited run unit --dry-run
grep -q 'primary-facilitator/part=run' "$T/kubectl-args" || fail "the limit counts what is not a run (a kept stack)"
printf 'unit-a-1|unit-a-1-s1\nunit-a-1|unit-a-1-s2\nunit-a-1|unit-a-1-s3\nunit-a-1|unit-a-1-s4\n' >"$T/active-jobs"
expect 0 'kind: Job' 'one run of four shards is one run under a limit of two' limited run unit --dry-run
rm -f "$T/active-jobs" "$T/kubectl-args"
expect 0 'no limit on runs at once' 'MAX_RUNS=0 takes the limit away' make -s client-limit NAME=lab-client MAX_RUNS=0
sed -i.bak 's/^client_max_runs = .*/client_max_runs = 1/' "$T/cluster.conf"
expect 0 'kind: Job' "a client's own 0 wins over the default for all" limited run unit --dry-run
sed -i.bak '/^client.lab-client.max_runs/d' "$T/cluster.conf"
expect 94 'its limit is 1' 'client_max_runs limits a client that has no number of its own' limited run unit --dry-run
make -s client-limit NAME=lab-client MAX_RUNS=5 >/dev/null
rm -f "$T/state/kubeconfig"

# A machine that is a client holds no cluster: a cluster command there says where to run it.
expect fail 'is a client of the primary at agent@primary.invalid' 'a cluster command on a client says it belongs on the primary' \
  env PRIMARY_FACILITATOR_ENDPOINT="$CLIENT" make -s test-queue
echo x >"$CO/untracked-and-new"
expect 0 'kind: Job' 'uncommitted work on the client does not stop a run of its commit' as_client run unit --dry-run

# A pipeline run asked for from a client: the request goes to the primary's queue with the commit.
expect 94 'has no pipeline on this cluster' 'a client asking for a pipeline the primary does not have is answered not usable' as_client pipeline request --dry-run
mkdir -p "$T/pipelines"
printf 'project = example-project\nnode lab-host-a\n' >"$T/pipelines/pipeline-1.conf"
echo applied >"$T/pipelines/pipeline-1.tfstate"
sed -i.bak 's/^client_pipeline_build = .*/client_pipeline_build = 1/' "$T/cluster.conf"
expect 94 'names no pipeline_stack and pipeline_stages' 'a project whose manifest has nothing for a pipeline is answered not usable' as_client pipeline request --dry-run
printf 'pipeline_stack = deploy/test-stack\npipeline_stages = unit\n' >>"$CO/.primary-facilitator/project.conf"
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -am pipeline
REF=$(git -C "$CO" rev-parse HEAD)
expect 0 'join the run or the request' 'a pipeline request from a client reaches the queue of the primary' as_client pipeline request --dry-run
grep -q "${REF:0:12}" "$OUT" || fail "the request is not for the commit of the client"
ok "the request is for the client's commit"
expect 0 '^pipeline-1 .*example-project' 'pipeline status from a client is answered by the primary' as_client pipeline status
expect fail 'on the primary only' 'a client cannot keep a stack' as_client pipeline request --keep
expect fail 'a client may ask for' 'serve refuses --keep itself' serve "primary-facilitator example-project $REF pipeline request --keep"
expect fail 'a client may ask for' 'serve refuses a pipeline action it does not know' serve "primary-facilitator example-project $REF pipeline remove"
sed -i.bak 's/^client_pipeline_build = .*/client_pipeline_build = 0/' "$T/cluster.conf"
expect 94 'the operator has not allowed that' "a client's commit may not have its own cluster manifests applied, by default" as_client pipeline request --dry-run
printf 'pipeline_build = make images\n' >>"$CO/.primary-facilitator/project.conf"
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -am build
REF=$(git -C "$CO" rev-parse HEAD)
expect 94 'the operator has not allowed that' "nor name a command that runs on the primary" as_client pipeline request --dry-run
sed -i.bak 's/^client_pipeline_build = .*/client_pipeline_build = 1/' "$T/cluster.conf"
expect 0 'in a clean checkout\|join the run or the request' 'with client_pipeline_build = 1 the operator allows it' as_client pipeline request --dry-run
echo 2 >"$T/active-runs"; echo cluster >"$T/state/kubeconfig"
make -s client-limit NAME=lab-client MAX_RUNS=2 >/dev/null
expect 94 'its limit is 2' "a pipeline request counts against the client's limit" limited pipeline request --dry-run
make -s client-limit NAME=lab-client MAX_RUNS=5 >/dev/null
rm -f "$T/state/kubeconfig"
rm -rf "$T/pipelines"

# What a client's commit says of itself cannot reach beyond its project.
M=$CO/.primary-facilitator/project.conf
as_other() { git -C "$CO" add -A .primary-facilitator && git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -m probe; }
git -C "$CO" checkout -q -b probe
sed 's/^name = .*/name = example-other/' "$M" >"$T/manifest" && cp "$T/manifest" "$M"
as_other
SENT=$(git -C "$CO" rev-parse HEAD)
git -C "$T/state/sources/example-project" fetch -q "$CO" "$SENT"
expect 94 "sent as project example-project and its manifest names 'example-other'" "a commit cannot speak for another project, whose secrets its jobs would get" \
  serve "primary-facilitator example-project $SENT run unit --dry-run"
echo 'PRIVATE-TO-THE-PRIMARY' >"$T/private"
ln -s "$T/private" "$CO/.primary-facilitator/setup.sh"
sed 's/^name = .*/name = example-project/; s|^image_setup =.*|image_setup = .primary-facilitator/setup.sh|' "$M" >"$T/manifest" && cp "$T/manifest" "$M"
as_other
mkdir -p "$T/docker-bin"
cat >"$T/docker-bin/docker" <<F
#!/bin/sh
[ "\$1" = build ] || exit 1
for last; do :; done
cp "\$last/setup.sh" "$T/setup-seen"
exit 1
F
chmod +x "$T/docker-bin/docker"
(export PATH="$T/docker-bin:$PATH"; as_client run unit --fresh --detach) >"$OUT" 2>&1 || true
[ -f "$T/setup-seen" ] || fail "the image build was not reached"
! grep -q PRIVATE "$T/setup-seen" || fail "a link in a client's commit was followed to a file of the primary"
ok "a link in a client's commit is not followed: no file of the primary gets into the image"
push_to() { (cd "$CO" && GIT_SSH_COMMAND=$T/fake-ssh git push --no-verify --force "ssh://agent@primary.invalid/example-project" "HEAD~1:$1"); }
expect 0 'lab-client' "a client may move its own ref" push_to refs/primary-facilitator/lab-client
expect fail 'hidden ref' "but not a branch of the project" push_to refs/heads/main
expect fail 'hidden ref' "nor another client's commit" push_to refs/primary-facilitator/lab-other
git -C "$CO" checkout -q -f main
expect 0 '^usable$' 'and its next request is answered as before' as_client discover

expect fail 'a client may ask for' 'serve refuses a command that is not a request about runs' serve 'rm -rf /tmp/x'
expect fail 'a client may ask for' 'serve refuses a shell' serve ''
expect fail 'a client may ask for' 'serve refuses a ref of its own choosing' serve "primary-facilitator example-project $REF run unit --ref main"
expect fail 'a client may ask for' 'serve refuses a project name with a path in it' serve "primary-facilitator ../x $REF status"
# A failed connection says whether nothing answered (network or host) or the key was refused (auth).
unreachable() { printf '#!/bin/sh\necho "%s" >&2\nexit 255\n' "$1" >"$T/fake-ssh-down"; chmod +x "$T/fake-ssh-down"
  (cd "$CO" && PRIMARY_FACILITATOR_ENDPOINT=$CLIENT PRIMARY_FACILITATOR_SSH=$T/fake-ssh-down "$CLI" discover); }
expect 94 'cannot be used: network or host: the primary did not answer' 'a primary that does not answer is named a network or host failure' \
  unreachable 'ssh: connect to host lab-host-a port 22: Operation timed out'
expect 94 'cannot be used: network: no route to the primary' 'no route is named a network failure' \
  unreachable 'ssh: connect to host lab-host-a port 22: No route to host'
expect 94 'cannot be used: auth: the primary answered and refused' 'a refused key is named an auth failure' \
  unreachable 'agent@lab-host-a: Permission denied (publickey).'
expect 94 'network or host: the primary did not answer; it is off, asleep or behind a firewall (ssh: connect to host lab-host-a port 22: Host is down)$' \
  "macOS's \"Host is down\" is named a network or host failure, and ssh's line is quoted, not git's advice" \
  unreachable 'ssh: connect to host lab-host-a port 22: Host is down'
expect 94 'auth: the primary answered and refused this client.s key; check the client enrolment (agent@lab-host-a: Permission denied (publickey).)$' \
  "the line that says the cause is quoted, not the advice git prints after every failure" \
  unreachable 'agent@lab-host-a: Permission denied (publickey).
fatal: Could not read from remote repository.
Please make sure you have the correct access rights
and the repository exists.'
UNSENT=0000000000000000000000000000000000000001
expect 94 'has not reached the primary' 'a commit the primary never received is not usable' serve "primary-facilitator example-project $UNSENT run unit"
# A question about runs after the checkout moved on (a commit made, a pull): the client sends no
# commit with it, and it is answered with the project as the commit it last sent describes it.
expect any '^RUN  *STAGE ' 'status asked from a checkout that moved on is answered' serve "primary-facilitator example-project $UNSENT status"
! grep -q 'has not reached the primary' "$OUT" || fail "status was refused for a commit the client did not send: $(cat "$OUT")"
ok 'and is not refused for the commit the client stands on'
for asked in 'cancel example-run' 'wait example-run' 'logs example-run' queue 'pipeline status'; do
  serve "primary-facilitator example-project $UNSENT $asked" >"$OUT" 2>&1 || true
  ! grep -q 'has not reached the primary' "$OUT" || fail "$asked was refused for a commit the client did not send"
  ok "$asked is answered from a checkout that moved on"
done
expect fail '--last takes a number' 'benchmark refuses a count of runs that is not one' serve "primary-facilitator example-project $UNSENT benchmark --last x"
expect fail '--stage takes a name' 'benchmark refuses a stage that is not a name' serve "primary-facilitator example-project $UNSENT benchmark --stage ../x"
expect 94 'has not reached the primary' 'a pipeline is still waited for by its commit' serve "primary-facilitator example-project $UNSENT pipeline wait"
expect 94 'has not reached the primary' 'a client that sent nothing is not answered with the commit of another' \
  env SSH_ORIGINAL_COMMAND="primary-facilitator example-project $UNSENT status" "$CLI" serve lab-other
expect 94 'has not reached the primary' 'a project no client ever sent is not usable' serve "primary-facilitator example-other $UNSENT status"
expect 0 'contract 1' 'serve answers the version check' serve 'primary-facilitator version'
expect 0 'lab-client  *ssh-ed25519 .* example-project' 'client-list names the projects a client has sent' make -s client-list
# A project the client never sent, last in the listing, must not end the list (it did, under pipefail).
git init -q "$T/state/sources/zz-other-project"
expect 0 'lab-client  *ssh-ed25519 .* example-project' 'client-list lists a client that has not sent every project' make -s client-list
rm -rf "$T/state/sources/zz-other-project"
expect 0 'no longer kept: example-project' 'client-remove takes the access away and stops keeping what the client sent' make -s client-remove NAME=lab-client
! grep -q lab-client "$PRIMARY_FACILITATOR_AUTHORIZED_KEYS" || fail "the key line is still there"
ok 'the key line is gone'
! git -C "$T/state/sources/example-project" rev-parse -q --verify refs/primary-facilitator/lab-client >/dev/null || fail "the removed client's commit is still named"
! grep -q 'client.lab-client' "$T/cluster.conf" || fail "the removed client's limit is still in the configuration"
ok "a removed client's commits and limit are forgotten"
[ "$(git -C "$T/state/sources/example-project" cat-file -t "$REF")" = commit ] || fail "the commit a waiting run needs was deleted at once"
ok 'a run still waiting can fetch its commit'

# Moving the configuration to another machine.
BK=$T/../primary-facilitator-test-backup.$$
NEW=$T/../primary-facilitator-test-new.$$
mkdir -p "$BK" "$NEW" "$T/state" "$T/ssh"
# shellcheck disable=SC2064
trap "end_followers; rm -rf '$BK' '$NEW' '$T'" EXIT
printf 'node lab-host-a 192.0.2.11 agent\n' >"$T/cluster.conf"
echo secret >"$T/state/kubeconfig"
echo 192.0.2.1 >"$T/state/primary"
make -s primary-backup TO="$BK" >/dev/null
ARCHIVE=$(ls "$BK"/*.tar.gz)
restore() { PRIMARY_FACILITATOR_LOCAL_DIR=$NEW/${T##*/} make -s primary-restore FROM="$ARCHIVE" "$@"; }
expect fail 'usage: make primary-restore' 'primary-restore needs an archive' make -s primary-restore
expect 0 'make cluster-init' 'primary-restore on a new machine says how the cluster is formed there' restore
[ -f "$NEW/${T##*/}/cluster.conf" ] && [ ! -e "$NEW/${T##*/}/state/kubeconfig" ] && [ ! -e "$NEW/${T##*/}/state/primary" ] ||
  fail "the restore must bring the configuration and leave the old cluster's credentials and address out"
ok "the configuration moves; the old cluster's credentials and address do not"
expect fail 'already has a configuration' 'primary-restore does not write over a configuration' restore
expect 0 'make cluster-status' 'SAME_MACHINE=1 restores the cluster credentials too' restore SAME_MACHINE=1 FORCE=1
[ -f "$NEW/${T##*/}/state/kubeconfig" ] || fail "SAME_MACHINE=1 left the credentials out"
ok 'on the same machine everything comes back'

# Sessions.
expect 0 'tmux new-session -d -s primary-facilitator-first' 'session-start DRY_RUN shows the detached session and starts nothing' \
  env PRIMARY_FACILITATOR_PROFILE="$CO/.primary-facilitator/project.conf" make -s session-start NAME=first DIR="$CO" DRY_RUN=1
expect fail 'NAME must be' 'a session name with odd characters is refused' make -s session-start NAME='a b' DRY_RUN=1
expect 0 '^SESSION ' 'session-list prints its table' make -s session-list
printf 'all %d checks passed\n' "$n"
