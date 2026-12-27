#!/usr/bin/env bash
# Test of primary-init and primary-check in a temporary directory. Changes nothing on the machine.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
CONF=$PRIMARY_FACILITATOR_LOCAL_DIR/cluster.conf
KEY=$PRIMARY_FACILITATOR_LOCAL_DIR/ssh/id_ed25519

expect fail 'make primary-init' 'primary-check before init says what to run' make -s primary-check
expect 0 'ssh-keygen' 'primary-init DRY_RUN prints the plan' make -s primary-init DRY_RUN=1
[ ! -e "$CONF" ] && [ ! -e "$KEY" ] || fail "DRY_RUN created files"
ok 'primary-init DRY_RUN changes nothing'
expect 0 'recorded primary_addr = 192.0.2.7' 'primary-init creates configuration and key, records the address' \
  make -s primary-init PRIMARY_ADDR=192.0.2.7
[ "$(stat -c %a "$KEY" 2>/dev/null || stat -f %Lp "$KEY")" = 600 ] || fail "the fleet key is not mode 600"
grep -q '^primary_addr = 192.0.2.7$' "$CONF" || fail "primary_addr not written"
[ "$(grep -c '^primary_addr' "$CONF")" = 1 ] || fail "primary_addr written twice"
ok 'key is private and the address is set exactly once'
before=$(cksum "$CONF" "$KEY")
expect 0 'primary initialised' 'primary-init repeated succeeds' make -s primary-init
[ "$before" = "$(cksum "$CONF" "$KEY")" ] || fail "a repeated primary-init changed the configuration or the key"
ok 'primary-init repeated changes nothing'
expect 0 'recorded primary_addr = 192.0.2.8' 'primary-init PRIMARY_ADDR= updates the address' \
  make -s primary-init PRIMARY_ADDR=192.0.2.8
grep -q '^k3s_channel = stable$' "$CONF" || fail "other settings were lost"
ok 'other settings survive'
expect fail 'not an address of this machine' 'primary-check fails on an address this machine does not have' make -s primary-check
expect any 'fleet-key' 'primary-check prints the table' make -s primary-check
expect 0 'read-only checks' 'primary-check DRY_RUN prints the plan' make -s primary-check DRY_RUN=1
T=${PRIMARY_FACILITATOR_LOCAL_DIR:?}
mkdir -p "$T/fake" "$T/state"
printf '#!/bin/sh\necho "permission denied while trying to connect" >&2; exit 1\n' >"$T/fake/docker" && chmod +x "$T/fake/docker"
expect fail 'FAIL  docker .*this user cannot use it' 'primary-check fails when Docker refuses this user' env PATH="$T/fake:$PATH" make -s primary-check
# The copy of the cluster's credentials, with a certificate that ends soon.
credentials() { # DAYS
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj /CN=test -days "$1" -keyout /dev/null -out "$T/cert.pem" 2>/dev/null
  printf 'users:\n- user:\n    client-certificate-data: %s\n' "$(base64 <"$T/cert.pem" | tr -d '\n')" >"$T/state/kubeconfig"
}
credentials 10
expect any 'warn  credentials .*end in [0-9]* days.*make cluster-init renews them' "primary-check warns before the cluster's credentials end" make -s primary-check
credentials 300
expect any 'ok    credentials *valid until' 'and says until when they hold' make -s primary-check
rm -f "$T/state/kubeconfig"
B=$(mktemp -d)
expect fail 'outside this repository' 'primary-backup refuses a place inside the repository' make -s primary-backup TO=docs
expect 0 'wrote .*primary-facilitator-local-' 'primary-backup writes one archive' make -s primary-backup TO="$B"
F=$(ls "$B"/primary-facilitator-local-*.tar.gz)
[ "$(stat -c %a "$F" 2>/dev/null || stat -f %Lp "$F")" = 600 ] || fail "the archive is readable by others"
tar -tzf "$F" | grep 'ssh/id_ed25519$' >/dev/null && tar -tzf "$F" | grep 'cluster.conf$' >/dev/null || fail "the archive lacks the key or the configuration"
ok 'the archive is private and holds the key and the configuration'
rm -rf "$B"
printf 'all %d checks passed\n' "$n"
