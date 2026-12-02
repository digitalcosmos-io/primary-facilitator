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
mkdir -p "$T/state/images"
echo 'primary-facilitator/example-project-runner:abc123' >"$T/state/images/example-project"
expect 0 'primary-facilitator/client: "lab-client"' 'a run from a client is submitted by the primary and carries the client name' as_client run unit --dry-run
grep -q "name: PRIMARY_FACILITATOR_REF, value: \"$REF\"" "$OUT" || fail "the run does not test the commit the client is on"
ok "the run tests the client's commit"
[ -z "$(find "$T/state/sources" -maxdepth 1 -name 'example-project-*')" ] || fail "a served request left its tree behind"
ok 'a served request leaves no tree behind'
expect fail 'work on the primary only' 'a client cannot ask for --on-primary' as_client run unit --on-primary
echo x >"$CO/untracked-and-new"
expect 0 'kind: Job' 'uncommitted work on the client does not stop a run of its commit' as_client run unit --dry-run

expect fail 'a client may ask for' 'serve refuses a command that is not a request about runs' serve 'rm -rf /tmp/x'
expect fail 'a client may ask for' 'serve refuses a shell' serve ''
expect fail 'a client may ask for' 'serve refuses a ref of its own choosing' serve "primary-facilitator example-project $REF run unit --ref main"
expect fail 'a client may ask for' 'serve refuses a project name with a path in it' serve "primary-facilitator ../x $REF status"
expect 94 'has not reached the primary' 'a commit the primary never received is not usable' serve "primary-facilitator example-project 0000000000000000000000000000000000000001 status"
expect 0 'contract 1' 'serve answers the version check' serve 'primary-facilitator version'
expect 0 'lab-client  *ssh-ed25519  *example-project' 'client-list names the projects a client has sent' make -s client-list
expect 0 'client lab-client removed' 'client-remove takes the access away' make -s client-remove NAME=lab-client
! grep -q lab-client "$PRIMARY_FACILITATOR_AUTHORIZED_KEYS" || fail "the key line is still there"
ok 'the key line is gone'

# Moving the configuration to another machine.
BK=$T/../primary-facilitator-test-backup.$$
NEW=$T/../primary-facilitator-test-new.$$
mkdir -p "$BK" "$NEW" "$T/state" "$T/ssh"
# shellcheck disable=SC2064
trap "rm -rf '$BK' '$NEW' '$T'" EXIT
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
