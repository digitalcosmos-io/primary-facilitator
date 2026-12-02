#!/usr/bin/env bash
# Test of a client and its primary over a real SSH connection: a disposable SSH host (container)
# is the primary, this machine the client. What the restricted key lets through and what it
# refuses is decided by a real sshd, not by a stand-in. The cluster behind the primary is a file
# of node capacities, as in the other tests.
# Touches nothing outside a temporary directory and a container labelled primary-facilitator.test.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
IMAGE=primary-facilitator-test-sshd
HOST=primary-facilitator-test-primary
THERE=/home/agent/primary-facilitator
# shellcheck source=tests/lib.sh
. tests/lib.sh
T=$PRIMARY_FACILITATOR_LOCAL_DIR
CLI=$ROOT/bin/primary-facilitator
CO=$T/example-project
export PRIMARY_FACILITATOR_ENDPOINT=$T/client-home/endpoint.json

cleanup() {
  docker rm -f "$HOST" >/dev/null 2>&1 || true
  rm -rf "$T"
}
trap cleanup EXIT
on_primary() { docker exec -u agent "$@"; }

docker build -q -t "$IMAGE" --label primary-facilitator.test=1 tests/sshd >/dev/null
docker rm -f "$HOST" >/dev/null 2>&1 || true
# SetEnv gives every session of this sshd the file that stands in for the cluster.
docker run -d --name "$HOST" --label primary-facilitator.test=1 "$IMAGE" \
  /usr/sbin/sshd -D -e -o "SetEnv=PRIMARY_FACILITATOR_NODES_FILE=/home/agent/nodes" >/dev/null
ADDR=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$HOST")
i=0
until (exec 3<>"/dev/tcp/$ADDR/22") 2>/dev/null; do i=$((i + 1)); [ "$i" -lt 50 ] || fail "the test host did not start"; sleep 0.2; done

# The primary's installation: this tree as it is now, without anything local to this machine.
tar -c --exclude=./config/local --exclude=./.git --exclude=./website --exclude=./site --exclude=node_modules . |
  on_primary -i "$HOST" sh -c "mkdir -p $THERE && tar -x -C $THERE"
on_primary "$HOST" sh -c "printf 'lab-host-a 7000 13000 7000 13000\n' >/home/agent/nodes"

mkdir -p "$CO"
git -C "$CO" init -q -b main
(cd "$CO" && "$CLI" project init >/dev/null)
git -C "$CO" add -A
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -m init
REF=$(git -C "$CO" rev-parse HEAD)
as_client() { (cd "$CO" && "$CLI" "$@"); }
KEY=$T/client-home/client_ed25519
direct() { ssh -T -i "$KEY" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$@"; }

expect 0 "make client-add NAME=lab-client CLIENT_KEY='ssh-ed25519 " 'client-init creates the key of this machine' \
  env BIN_DIR="$T/bin" "$CLI" client init "agent@$ADDR" --name lab-client
expect 94 'did not answer this client' 'before client-add the primary refuses the key' "$CLI" client check
expect 94 'cannot be reached or refused this client' 'before client-add a command is answered not usable' as_client discover
expect 0 'client lab-client may now use' 'client-add on the primary lets the key in' \
  on_primary -e NAME=lab-client -e MAX_RUNS=3 -e CLIENT_KEY="$(cat "$KEY.pub")" "$HOST" "$THERE/scripts/client.sh" add
expect 0 "client 'lab-client' -> agent@$ADDR: primary-facilitator .* (contract 1)" 'client-check is answered by the primary over SSH' "$CLI" client check

expect 0 '^usable$' 'discover travels to the primary and its answer comes back' as_client discover
grep -q 'project: example-project (manifest)' "$OUT" || fail "the primary did not read the project from the commit sent over SSH"
ok "the primary read the project's manifest from the commit that came over SSH"
[ "$(on_primary "$HOST" git -C "$THERE/config/local/state/sources/example-project" rev-parse refs/primary-facilitator/lab-client)" = "$REF" ] ||
  fail "the commit is not in the primary's repository of the project"
ok 'the commit was pushed through the restricted key'
expect 0 '"usable": true' 'a program on the client gets the JSON answer' as_client discover --json
on_primary "$HOST" sh -c "mkdir -p $THERE/config/local/state/images && echo primary-facilitator/example-project-runner:abc123 >$THERE/config/local/state/images/example-project"
expect 0 'primary-facilitator/client: "lab-client"' 'a run asked for here is prepared on the primary under the client name' as_client run unit --dry-run
grep -q "name: PRIMARY_FACILITATOR_REF, value: \"$REF\"" "$OUT" || fail "the run does not test the commit of this machine"
ok 'the run tests the commit of this machine'
expect 95 'usage: primary-facilitator run' "the primary's exit code comes back unchanged" as_client run --dry-run
expect 94 'has no pipeline on this cluster' 'a pipeline request passes the restricted key and is answered by the primary' as_client pipeline request --dry-run
expect 0 'lab-client  *ssh-ed25519  *-  *3  *example-project' 'client-list on the primary shows the client, its limit and its project' \
  on_primary "$HOST" "$THERE/scripts/client.sh" list

# What the key cannot do, asked of the real sshd with the key itself.
expect fail 'a client may ask for' 'the key gets no shell command' direct "agent@$ADDR" id
expect fail 'a client may ask for' 'the key gets no login' direct "agent@$ADDR"
expect fail 'a client may ask for' 'the key cannot push outside the projects' direct "agent@$ADDR" "git-receive-pack '/home/agent/.ssh'"
expect fail 'a client may ask for' 'the key cannot read a repository back' direct "agent@$ADDR" "git-upload-pack '/example-project'"
[ -z "$(on_primary "$HOST" sh -c 'ls /home/agent/.ssh | grep -v authorized_keys || true')" ] || fail "something was written beside the key file"
ok "nothing but the key line is in the primary's SSH directory"

expect 0 'client lab-client removed' 'client-remove on the primary takes the access away' on_primary -e NAME=lab-client "$HOST" "$THERE/scripts/client.sh" remove
expect 94 'cannot be reached or refused this client' 'a removed client is answered not usable' as_client discover
docker rm -f "$HOST" >/dev/null
expect 94 'not usable' 'with the primary gone a command is answered not usable, not left hanging' as_client run unit
expect 0 'no longer a client' 'client-leave removes the key and the settings of this machine' "$CLI" client leave
[ ! -e "$KEY" ] && [ ! -e "$PRIMARY_FACILITATOR_ENDPOINT" ] || fail "the key or the settings are still there"
ok 'nothing of the client is left on this machine'
printf 'all %d checks passed\n' "$n"
