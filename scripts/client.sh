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

# limit_of NAME — "N" from the client's own line, "N (default)" from client_max_runs, or "-".
limit_of() {
  local own all
  own=$(conf_get "client.$1.max_runs") all=$(conf_get client_max_runs)
  if [ -n "$own" ]; then printf '%s' "$own"; elif [ "${all:-0}" != 0 ]; then printf '%s (default)' "$all"; else printf '%s' -; fi
}

# set_limit — record MAX_RUNS for the client NAME in the configuration file.
set_limit() {
  [[ ${MAX_RUNS:-} =~ ^[0-9]+$ ]] || die "MAX_RUNS must be a number of runs; 0 is no limit: ${MAX_RUNS:-}"
  if dry; then plan @local "set client.$NAME.max_runs = $MAX_RUNS in $CONF"; return; fi
  ensure_local
  conf_set "client.$NAME.max_runs" "$MAX_RUNS"
}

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
  [ -z "${MAX_RUNS:-}" ] || [[ $MAX_RUNS =~ ^[0-9]+$ ]] || die "MAX_RUNS must be a number of runs; 0 is no limit: $MAX_RUNS"
  if dry; then plan @local "add to $AUTHORIZED: $line"; [ -z "${MAX_RUNS:-}" ] || set_limit; return; fi
  mkdir -p "${AUTHORIZED%/*}" && chmod 700 "${AUTHORIZED%/*}"
  touch "$AUTHORIZED" && chmod 600 "$AUTHORIZED"
  ! grep -q " $MARK:$NAME\$" "$AUTHORIZED" || die "a client named $NAME exists; make client-remove NAME=$NAME first"
  ! grep -qF "$blob" "$AUTHORIZED" || die "this key is already allowed on this machine (as a client or as a login key); a client needs a key of its own"
  printf '%s\n' "$line" >>"$AUTHORIZED"
  [ -z "${MAX_RUNS:-}" ] || set_limit
  # The verbs a client may ask for: bin/primary-facilitator, SERVED_COMMANDS (tests/client.sh holds them equal).
  say "client $NAME may now use this primary's cluster: discover, capacity, run, status, queue, logs, cancel, wait, pipeline, benchmark, stack, stop"
  say "runs at once: $(limit_of "$NAME" | sed 's/^-$/no limit (make client-limit NAME='"$NAME"' MAX_RUNS=<n>)/')"
  say "On that machine: make client-check"
}

# client_runs NAME — how many runs the client has working or waiting for a node. A run is one
# job, or the shards of one (their group): counting jobs made one run cut into four count as up
# to four against the client's limit. A stack the client keeps is not a run. Fails when the
# cluster does not answer. The same count as client_runs in bin/primary-facilitator.
client_runs() {
  local active
  active=$(kc --request-timeout=5s get jobs -A -l "$LABEL/client=$1,$LABEL/part=run" \
    -o jsonpath='{range .items[?(@.status.active)]}{.metadata.labels.primary-facilitator/group}{"|"}{.metadata.name}{"\n"}{end}' 2>/dev/null) || return 1
  printf '%s\n' "$active" | awk -F'|' 'NF == 2 { k = ($1 != "" ? $1 : $2); if (!(k in seen)) { seen[k] = 1; n++ } } END { print n + 0 }'
}

cmd_client_list() {
  if dry; then plan @local "read-only: the client lines of $AUTHORIZED"; return; fi
  printf '%-20s %-14s %-5s %-14s %s\n' CLIENT KEY RUNS LIMIT PROJECTS_SENT
  [ -f "$AUTHORIZED" ] || return 0
  local name kind sent runs
  while read -r kind name; do
    sent=$(for d in "$STATE"/sources/*/; do [ -d "$d.git" ] || continue; if git -C "$d" rev-parse -q --verify "refs/primary-facilitator/$name" >/dev/null 2>&1; then basename "$d"; fi; done | tr '\n' ' ')
    # Runs of this client that are working or waiting for a node; "-" when no cluster answers.
    runs=-
    [ ! -f "$KUBECONFIG_FILE" ] || runs=$(client_runs "$name") || runs=-
    printf '%-20s %-14s %-5s %-14s %s\n' "$name" "$kind" "$runs" "$(limit_of "$name")" "${sent:--}"
  done < <(awk -v m="$MARK:" '{ n = $NF } index(n, m) == 1 { for (i = 1; i <= NF; i++) if ($i ~ /^(ssh-|ecdsa-)/) k = $i; print k, substr(n, length(m) + 1) }' "$AUTHORIZED")
}

cmd_client_remove() {
  need_name
  local d forgotten=''
  if dry; then plan @local "remove the line ending in $MARK:$NAME from $AUTHORIZED, its limit from $CONF and the commits it sent from $STATE/sources"; return; fi
  [ -f "$AUTHORIZED" ] && grep -q " $MARK:$NAME\$" "$AUTHORIZED" || die "no client named $NAME"
  grep -v " $MARK:$NAME\$" "$AUTHORIZED" >"$AUTHORIZED.primary-facilitator-tmp" || true
  cat "$AUTHORIZED.primary-facilitator-tmp" >"$AUTHORIZED" && rm -f "$AUTHORIZED.primary-facilitator-tmp"
  if [ -f "$CONF" ] && [ -n "$(conf_get "client.$NAME.max_runs")" ]; then
    grep -v "^[[:space:]]*client\.$NAME\.max_runs[[:space:]]*=" "$CONF" >"$CONF.tmp" || true
    cat "$CONF.tmp" >"$CONF" && rm -f "$CONF.tmp"
  fi
  # What the client sent is no longer named by anything here. The commits themselves stay until
  # git's own housekeeping drops them (two weeks by default), so a run of them that is still
  # waiting for a node can fetch its commit.
  for d in "$STATE"/sources/*/; do
    [ -d "$d.git" ] && git -C "$d" rev-parse -q --verify "refs/primary-facilitator/$NAME" >/dev/null 2>&1 || continue
    git -C "$d" update-ref -d "refs/primary-facilitator/$NAME"
    forgotten="$forgotten$(basename "$d") "
  done
  say "client $NAME removed; runs it started stay until they end (make test-status)"
  [ -z "$forgotten" ] || say "the commits it sent are no longer kept: ${forgotten% }"
}

cmd_client_limit() {
  need_name
  [ -n "${MAX_RUNS:-}" ] || die "usage: make client-limit NAME=$NAME MAX_RUNS=<runs at once; 0 is no limit>"
  dry || { [ -f "$AUTHORIZED" ] && grep -q " $MARK:$NAME\$" "$AUTHORIZED"; } || die "no client named $NAME (make client-list)"
  set_limit
  dry || say "client $NAME: $([ "$MAX_RUNS" = 0 ] && echo 'no limit on runs at once' || echo "at most $MAX_RUNS run(s) at once; a request beyond that is answered 'not usable' and the project runs the stage locally")"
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
  limit) cmd_client_limit ;;
  init) cmd_client_init ;;
  check) "$ROOT/bin/primary-facilitator" client check ;;
  leave) if dry; then plan @local "remove this machine's client key and settings"; else "$ROOT/bin/primary-facilitator" client leave; fi ;;
  *) die "usage: $0 add|list|remove|limit|init|check|leave" ;;
esac
