#!/usr/bin/env bash
# What a test job runs: fetch one commit, put the secret files in place, run one stage command.
#
# Inputs (environment, set by the job):
#   PF_REPOSITORY   where to fetch from            PF_REF       the commit (or ref) under test
#   PF_COMMAND      the stage command               PF_STAGE     its name, for the log
#   PF_FETCH_DEPTH  how much history to fetch: 1 (default) the commit alone, N that many
#                   commits back, 0 everything reachable from it
#   PF_SECRET_FILES "id=target id=target …": files mounted at /pf/secret-files/<id>, and where
#                   the stage needs them, relative to the checkout
#   CODE_HOST_TOKEN optional; used for an https fetch, never written to disk or to the log
#   DOCKER_HOST     set when the job has a private Docker daemon; waited for before the stage
#   FACILITATOR_SIZE / FACILITATOR_CPUS / FACILITATOR_MEMORY_MB   what this run was given
# Exit: the stage command's own code; 90 the commit could not be fetched; 91 bad input;
#       92 the Docker daemon did not come up.
set -euo pipefail
{ set +x; } 2>/dev/null

log() { printf '[run-stage] %s\n' "$*"; }
: "${PF_REPOSITORY:?}" "${PF_REF:?}" "${PF_COMMAND:?}"
CHECKOUT=${PF_CHECKOUT:-/work/checkout}

log "stage ${PF_STAGE:-?} of $PF_REF"
log "size ${FACILITATOR_SIZE:-unset}: ${FACILITATOR_CPUS:-?} CPUs, ${FACILITATOR_MEMORY_MB:-?} MB"

# The token reaches git through an askpass helper that reads the environment: it is never an
# argument, never in the repository's configuration, never in the remote URL.
if [ -n "${CODE_HOST_TOKEN:-}" ]; then
  askpass=$(mktemp)
  printf '#!/bin/sh\ncase "$1" in Username*) echo x-access-token ;; *) printf "%%s\\n" "$CODE_HOST_TOKEN" ;; esac\n' >"$askpass"
  chmod 700 "$askpass"
  export GIT_ASKPASS=$askpass GIT_TERMINAL_PROMPT=0
fi

rm -rf "$CHECKOUT"
git init -q "$CHECKOUT"
git -C "$CHECKOUT" remote add origin "$PF_REPOSITORY"
wanted=${PF_FETCH_DEPTH:-1}
case $wanted in
  0) depth='' ;;
  *[!0-9]*) log "PF_FETCH_DEPTH must be a number"; exit 91 ;;
  *) depth="--depth=$wanted" ;;
esac
# A pod that has just started may not be admitted by the source's network policy for a couple of
# seconds, so the first attempt can be refused. Try for a quarter of a minute before giving up.
attempt=1
# shellcheck disable=SC2086
until git -C "$CHECKOUT" fetch -q $depth origin "$PF_REF" 2>/tmp/fetch.err; do
  if [ "$attempt" -ge 6 ]; then
    cat /tmp/fetch.err >&2
    log "could not fetch $PF_REF from the repository"
    exit 90
  fi
  attempt=$((attempt + 1))
  sleep 3
done
[ "$attempt" = 1 ] || log "fetched on attempt $attempt"
git -C "$CHECKOUT" -c advice.detachedHead=false checkout -q FETCH_HEAD
log "checked out $(git -C "$CHECKOUT" rev-parse --short HEAD)"

for pair in ${PF_SECRET_FILES:-}; do
  id=${pair%%=*} target=${pair#*=}
  case $target in /* | *..*) log "refusing secret target outside the checkout: $id"; exit 91 ;; esac
  [ -f "/pf/secret-files/$id" ] || { log "secret file not mounted: $id"; exit 91; }
  mkdir -p "$CHECKOUT/$(dirname "$target")"
  install -m 0600 "/pf/secret-files/$id" "$CHECKOUT/$target"
  log "placed secret file $id"
done

if [ -n "${DOCKER_HOST:-}" ]; then
  i=0
  until docker info >/dev/null 2>&1; do
    i=$((i + 1))
    [ "$i" -lt 60 ] || { log "the Docker daemon at $DOCKER_HOST did not come up"; exit 92; }
    sleep 1
  done
  log "Docker daemon ready"
fi

unset GIT_ASKPASS
cd "$CHECKOUT"
log "running: $PF_COMMAND"
rc=0
bash -c "$PF_COMMAND" || rc=$?
log "stage ${PF_STAGE:-?} finished with exit code $rc"
exit "$rc"
