#!/usr/bin/env bash
# Operator machines that use this primary's cluster without being part of it: let one in, list
# them, remove one (on the primary); become a client, check, leave (on the operator machine).
# Normally run through `make` (see `make help`). Procedure: docs/runbooks/08-operator-machines.md
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

# Where sshd reads the keys of the user the clients log in as. Replaced in tests.
AUTHORIZED=${PRIMARY_FACILITATOR_AUTHORIZED_KEYS:-$HOME/.ssh/authorized_keys}
MARK='primary-facilitator-client'

need_name() {
  [ -n "${NAME:-}" ] || die "add NAME=<the client's name>"
  [[ $NAME =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || die "NAME must be lowercase letters, digits and '-': $NAME"
}

# One line of authorized_keys per client. The key may do one thing: start this installation's
# command in serve mode, which accepts a commit of a project and a fixed set of requests about
# runs. No shell, no forwarding, no terminal.
cmd_client_add() {
  need_name
  local key=${CLIENT_KEY:-} blob line
  [ -n "$key" ] || die "usage: make client-add NAME=$NAME CLIENT_KEY='ssh-ed25519 AAAA…'   (printed by make client-init on that machine)"
  [[ $key =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-[a-z0-9-]+)\ [A-Za-z0-9+/=]+ ]] || die "CLIENT_KEY is not a public SSH key"
  blob=$(printf '%s' "$key" | awk '{print $1, $2}')
  line="restrict,command=\"$ROOT/bin/primary-facilitator serve $NAME\" $blob $MARK:$NAME"
  if dry; then plan @local "add to $AUTHORIZED: $line"; return; fi
  mkdir -p "${AUTHORIZED%/*}" && chmod 700 "${AUTHORIZED%/*}"
  touch "$AUTHORIZED" && chmod 600 "$AUTHORIZED"
  ! grep -q " $MARK:$NAME\$" "$AUTHORIZED" || die "a client named $NAME exists; make client-remove NAME=$NAME first"
  ! grep -qF "$blob" "$AUTHORIZED" || die "this key is already allowed on this machine (as a client or as a login key); a client needs a key of its own"
  printf '%s\n' "$line" >>"$AUTHORIZED"
  say "client $NAME may now use this primary's cluster: discover, capacity, run, status, logs, wait, cancel"
  say "On that machine: make client-check"
}

cmd_client_list() {
  if dry; then plan @local "read-only: the client lines of $AUTHORIZED"; return; fi
  printf '%-20s %-14s %s\n' CLIENT KEY PROJECTS_SENT
  [ -f "$AUTHORIZED" ] || return 0
  local name kind sent
  while read -r kind name; do
    sent=$(for d in "$STATE"/sources/*/; do [ -d "$d.git" ] || continue; git -C "$d" rev-parse -q --verify "refs/primary-facilitator/$name" >/dev/null 2>&1 && basename "$d"; done | tr '\n' ' ')
    printf '%-20s %-14s %s\n' "$name" "$kind" "${sent:--}"
  done < <(awk -v m="$MARK:" '{ n = $NF } index(n, m) == 1 { for (i = 1; i <= NF; i++) if ($i ~ /^(ssh-|ecdsa-)/) k = $i; print k, substr(n, length(m) + 1) }' "$AUTHORIZED")
}

cmd_client_remove() {
  need_name
  if dry; then plan @local "remove the line ending in $MARK:$NAME from $AUTHORIZED"; return; fi
  [ -f "$AUTHORIZED" ] && grep -q " $MARK:$NAME\$" "$AUTHORIZED" || die "no client named $NAME"
  grep -v " $MARK:$NAME\$" "$AUTHORIZED" >"$AUTHORIZED.primary-facilitator-tmp" || true
  cat "$AUTHORIZED.primary-facilitator-tmp" >"$AUTHORIZED" && rm -f "$AUTHORIZED.primary-facilitator-tmp"
  say "client $NAME removed; runs it started stay until they end (make test-status)"
}

# The three below run on the operator machine and are done by the command itself, which needs
# only Python and ssh, so that they work where this shell's tools differ (macOS).
cmd_client_init() {
  [ -n "${PRIMARY:-}" ] || die "usage: make client-init PRIMARY=<user>@<the primary's address> [NAME=<this machine>] [PORT=22]"
  if dry; then plan @local "create a key for this machine, link the command, record $PRIMARY as the primary; nothing is sent"; return; fi
  "$ROOT/bin/primary-facilitator" client init "$PRIMARY" ${NAME:+--name "$NAME"} ${PORT:+--port "$PORT"}
}

case ${1:-} in
  add) cmd_client_add ;;
  list) cmd_client_list ;;
  remove) cmd_client_remove ;;
  init) cmd_client_init ;;
  check) "$ROOT/bin/primary-facilitator" client check ;;
  leave) if dry; then plan @local "remove this machine's client key and settings"; else "$ROOT/bin/primary-facilitator" client leave; fi ;;
  *) die "usage: $0 add|list|remove|init|check|leave" ;;
esac
