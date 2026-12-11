#!/usr/bin/env bash
# What a test job runs: fetch one commit, put the secret files in place, run one stage command.
#
# Inputs (environment, set by the job):
#   PRIMARY_FACILITATOR_REPOSITORY   where to fetch from            PRIMARY_FACILITATOR_REF       the commit (or ref) under test
#   PRIMARY_FACILITATOR_COMMAND      the stage command               PRIMARY_FACILITATOR_STAGE     its name, for the log
#   PRIMARY_FACILITATOR_FETCH_REFS   branches to fetch as well, space-separated; each becomes
#                   origin/<branch> in the job, for stages that compare with the trunk
#   PRIMARY_FACILITATOR_FETCH_DEPTH  how much history to fetch: 1 (default) the commit alone, N that many
#                   commits back, 0 everything reachable from it
#   PRIMARY_FACILITATOR_SECRET_FILES "id=target id=target …": files mounted at /primary-facilitator/secret-files/<id>, and where
#                   the stage needs them, relative to the checkout
#   CODE_HOST_TOKEN optional; used for an https fetch, never written to disk or to the log
#   DOCKER_HOST     set when the job has a private Docker daemon; waited for before the stage
#   PRIMARY_FACILITATOR_SIZE / PRIMARY_FACILITATOR_CPUS / PRIMARY_FACILITATOR_MEMORY_MB   what this run was given
# Exit: the stage command's own code; 90 the commit could not be fetched; 91 bad input;
#       92 the Docker daemon did not come up.
set -euo pipefail
{ set +x; } 2>/dev/null

log() { printf '[run-stage] %s\n' "$*"; }
# A job that was not told what to run is bad input (91), never a verdict on the code.
for needed in PRIMARY_FACILITATOR_REPOSITORY PRIMARY_FACILITATOR_REF PRIMARY_FACILITATOR_COMMAND; do
  eval "value=\${$needed:-}"
  [ -n "$value" ] || { echo "[run-stage] $needed is not set or empty: this job was given no ${needed#PRIMARY_FACILITATOR_}" >&2; exit 91; }
done
CHECKOUT=${PRIMARY_FACILITATOR_CHECKOUT:-/work/checkout}

log "stage ${PRIMARY_FACILITATOR_STAGE:-?} of $PRIMARY_FACILITATOR_REF"
log "size ${PRIMARY_FACILITATOR_SIZE:-unset}: ${PRIMARY_FACILITATOR_CPUS:-?} CPUs, ${PRIMARY_FACILITATOR_MEMORY_MB:-?} MB"
log "image ${PRIMARY_FACILITATOR_IMAGE:-unknown}"

# The token reaches git through an askpass helper that reads the environment: it is never an
# argument, never in the repository's configuration, never in the remote URL.
if [ -n "${CODE_HOST_TOKEN:-}" ]; then
  askpass=$(mktemp)
  printf '#!/bin/sh\ncase "$1" in Username*) echo x-access-token ;; *) printf "%%s\\n" "$CODE_HOST_TOKEN" ;; esac\n' >"$askpass"
  chmod 700 "$askpass"
  export GIT_ASKPASS=$askpass GIT_TERMINAL_PROMPT=0
fi

# The clone, and every secret file placed in it, is removed when the stage ends: after a pass, a
# failure, or a signal that can be caught. (A stage killed outright cannot clean up; the facilitator
# then removes the whole pod.)
# Removing the clone never changes the verdict. A container the stage started may have written
# into the checkout as another user (root, through a bind mount); the runner cannot remove that,
# and under set -e the failed removal used to turn a passed stage into exit 1. What is the
# runner's own, the secret files included, is removed; the rest goes with the job's pod.
cleanup() {
  local status=$?
  rm -rf "$CHECKOUT" /tmp/fetch.err 2>/dev/null ||
    log "left in $CHECKOUT what a container wrote there as another user; it goes with the job"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 143' TERM INT

rm -rf "$CHECKOUT"
git init -q "$CHECKOUT"
git -C "$CHECKOUT" remote add origin "$PRIMARY_FACILITATOR_REPOSITORY"
wanted=${PRIMARY_FACILITATOR_FETCH_DEPTH:-1}
case $wanted in
  0) depth='' ;;
  *[!0-9]*) log "PRIMARY_FACILITATOR_FETCH_DEPTH must be a number"; exit 91 ;;
  *) depth="--depth=$wanted" ;;
esac
# A pod that has just started may not be admitted by the source's network policy for a couple of
# seconds, so the first attempt can be refused. Try for a quarter of a minute before giving up.
attempt=1
# shellcheck disable=SC2086
until git -C "$CHECKOUT" fetch -q $depth origin "$PRIMARY_FACILITATOR_REF" 2>/tmp/fetch.err; do
  if [ "$attempt" -ge 6 ]; then
    cat /tmp/fetch.err >&2
    log "could not fetch $PRIMARY_FACILITATOR_REF from the repository"
    exit 90
  fi
  if [ "$attempt" = 1 ]; then
    why=$(grep -v '^[[:space:]]*$' /tmp/fetch.err 2>/dev/null | tail -n 1 || true)
    log "waiting for the source to let this job in (first try: ${why:-git gave no message})"
  fi
  attempt=$((attempt + 1))
  sleep 3
done
[ "$attempt" = 1 ] || log "fetched the commit on try $attempt"
# Remembered now: every later fetch moves FETCH_HEAD.
commit=$(git -C "$CHECKOUT" rev-parse FETCH_HEAD)

# Other branches the stage reads. The source may hold a branch as its own (refs/heads) or as a
# copy of the code host's (refs/remotes/origin): the copy is the trunk as last fetched, so it wins.
set -f   # a pattern such as * or release/* is for git, not for the shell
for branch in ${PRIMARY_FACILITATOR_FETCH_REFS:-}; do
  case $branch in *..* | -* | *[!A-Za-z0-9._/*-]*) log "not a branch name or pattern: $branch"; exit 91 ;; esac
  case $branch in
    *\**)
      # A pattern: every branch the source has under it, its own and its copies of the code host's.
      # shellcheck disable=SC2086
      if git -C "$CHECKOUT" fetch -q $depth origin "+refs/heads/$branch:refs/remotes/origin/$branch" 2>/tmp/fetch.err; then
        # shellcheck disable=SC2086
        git -C "$CHECKOUT" fetch -q $depth origin "+refs/remotes/origin/$branch:refs/remotes/origin/$branch" 2>/dev/null || true
        log "fetched origin/$branch: $(git -C "$CHECKOUT" for-each-ref --format=x refs/remotes/origin | wc -l | tr -d ' ') branches"
        continue
      fi ;;
  esac
  # shellcheck disable=SC2086
  if git -C "$CHECKOUT" fetch -q $depth origin "+refs/remotes/origin/$branch:refs/remotes/origin/$branch" 2>/dev/null ||
    git -C "$CHECKOUT" fetch -q $depth origin "+refs/heads/$branch:refs/remotes/origin/$branch" 2>/tmp/fetch.err; then
    log "fetched origin/$branch"
  else
    cat /tmp/fetch.err >&2
    log "could not fetch branch $branch from the repository"
    exit 90
  fi
done
set +f

# Commands that need to know who they are (a merge, a tag, a test fixture that commits) get a
# neutral identity, unless the job or the image already set one. It is written to the user's git
# configuration and not exported: an exported identity would win over the one a repository, or
# a test fixture with `git -c user.email=…`, sets for itself.
if [ -z "${GIT_AUTHOR_EMAIL:-}" ] && ! git config --global user.email >/dev/null 2>&1; then
  if ! { git config --global user.name 'primary-facilitator job' && git config --global user.email job@primary-facilitator.invalid; } 2>/dev/null; then
    # No home directory to write to: the environment is the only place left.
    export GIT_AUTHOR_NAME='primary-facilitator job' GIT_AUTHOR_EMAIL=job@primary-facilitator.invalid
    export GIT_COMMITTER_NAME=$GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL=$GIT_AUTHOR_EMAIL
  fi
fi
git -C "$CHECKOUT" -c advice.detachedHead=false checkout -q "$commit"
log "checked out $(git -C "$CHECKOUT" rev-parse --short HEAD)"

for pair in ${PRIMARY_FACILITATOR_SECRET_FILES:-}; do
  id=${pair%%=*} target=${pair#*=}
  case $target in /* | *..*) log "refusing secret target outside the checkout: $id"; exit 91 ;; esac
  [ -f "/primary-facilitator/secret-files/$id" ] || { log "secret file not mounted: $id"; exit 91; }
  mkdir -p "$CHECKOUT/$(dirname "$target")"
  install -m 0600 "/primary-facilitator/secret-files/$id" "$CHECKOUT/$target"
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
  # What happens to the stage's own containers, recorded as it happens: a suite that removes its
  # stack when it fails leaves nothing to inspect afterwards, and the daemon goes with the job.
  EVENTS=$(mktemp)
  docker events --filter type=container --filter event=die --filter event=oom --filter event=kill \
    --format '{{.Action}} {{.Actor.Attributes.name}} exit={{index .Actor.Attributes "exitCode"}}' >"$EVENTS" 2>/dev/null &
  EVENTS_PID=$!
  # What the stage's containers use, sampled while it runs: they are accounted to the daemon
  # beside this container, so this container's own accounting (read at the end) never sees them.
  # One line per sample: time, CPU as a percentage of one core, memory in MiB, both summed.
  USAGE=$(mktemp)
  (
    while :; do
      docker stats --no-stream --format '{{.CPUPerc}} {{.MemUsage}}' 2>/dev/null | awk -v t="$(date +%s.%N)" '
        function mib(v,   n, u) { n = v + 0; u = v; sub(/^[0-9.]+/, "", u)
          return n * (u ~ /^GiB/ ? 1024 : u ~ /^GB/ ? 953.67 : u ~ /^MiB/ ? 1 : u ~ /^MB/ ? 0.9537 : u ~ /^KiB/ ? 1 / 1024 : u ~ /^kB/ ? 0.00095 : 0) }
        { c += $1 + 0; m += mib($2); seen = 1 }
        END { if (seen) printf "%s %.1f %.1f\n", t, c, m }' >>"$USAGE"
      sleep 1
    done
  ) &
  USAGE_PID=$!
  # How long the stage's containers were held back by their CPU limits (throttled), from the
  # daemon's own figures, which `docker stats` does not print: every 15 s, each container's
  # running total; at the end, the last total of each one, summed. One line per sample:
  # container, nanoseconds. A stage that sized its containers too small shows it here.
  THROTTLE=$(mktemp)
  (
    while :; do
      for c in $(docker ps -q --no-trunc 2>/dev/null); do
        t=$(curl -s -m 5 --unix-socket "${DOCKER_HOST#unix://}" "http://docker/containers/$c/stats?stream=false&one-shot=true" 2>/dev/null \
          | grep -o '"throttled_time":[0-9]*' | cut -d: -f2 | sort -n | tail -n 1)
        [ -z "$t" ] || printf '%s %s\n' "$c" "$t" >>"$THROTTLE"
      done
      sleep 15
    done
  ) &
  THROTTLE_PID=$!
fi

unset GIT_ASKPASS
cd "$CHECKOUT"
log "running: $PRIMARY_FACILITATOR_COMMAND"
rc=0
bash -c "$PRIMARY_FACILITATOR_COMMAND" || rc=$?
log "stage ${PRIMARY_FACILITATOR_STAGE:-?} finished with exit code $rc"
if [ -n "${EVENTS_PID:-}" ]; then
  kill "$EVENTS_PID" "${USAGE_PID:-}" "${THROTTLE_PID:-}" 2>/dev/null || true
  # Run its course on a red stage, or whenever the kernel killed one for memory: which of the
  # stage's containers ended, how, and the last lines of each one that ended badly.
  if [ "$rc" != 0 ] || grep -q '^oom ' "$EVENTS" 2>/dev/null; then
    bad=$(awk '$1 == "oom" || ($1 == "die" && $3 != "exit=0" && $3 != "exit=") {print $2}' "$EVENTS" 2>/dev/null | sort -u)
    if [ -n "$bad" ]; then
      # exit=137 without oom_killed is a kill, and most often the stage's own: its teardown
      # (docker compose down) after it gave up on a container that hung. The cause is then in the
      # stage's own lines above, not here (met: Postgres containers listed as 137, taken for the
      # cause, when the stage had waited 600 s for them to finish syncing to a busy disk).
      log "containers of this stage that ended badly (oom = killed for memory; exit=137 with oom_killed=false = killed, most often by the stage's own teardown after it gave up: its reason is in the stage's lines above):"
      grep -E '^(oom|die|kill) ' "$EVENTS" | grep -v ' exit=0$' | sort | uniq -c | sed 's/^/[run-stage]   /'
      for name in $bad; do
        if docker inspect "$name" >/dev/null 2>&1; then
          log "  $name: $(docker inspect "$name" --format 'state={{.State.Status}} exit={{.State.ExitCode}} oom_killed={{.State.OOMKilled}} memory_limit={{.HostConfig.Memory}}' 2>/dev/null)"
          docker logs --tail 20 "$name" 2>&1 | sed "s/^/[run-stage]   $name| /"
        else
          log "  $name: already removed by the stage; only the events above remain"
        fi
      done
    elif [ "$rc" != 0 ]; then
      log "no container of this stage ended badly: the failure is the stage's own"
    fi
  fi
fi
# The containers' use, integrated over the samples: CPU seconds are percent over the time each
# sample stood for; the memory peak is the largest sum seen at one moment.
if [ -s "${USAGE:-/nonexistent}" ]; then
  throttled=$(awk '{ if ($2 > t[$1]) t[$1] = $2 } END { for (c in t) s += t[c]; printf "%d", s / 1e9 }' "${THROTTLE:-/dev/null}" 2>/dev/null || echo 0)
  awk -v th="${throttled:-0}" 'NR > 1 { c += prev * ($1 - pt) / 100 } { pt = $1; prev = $2; if ($3 > m) m = $3 }
       END { if (NR) printf "[run-stage] inner used: cpu_seconds=%d memory_peak_mb=%d throttled_seconds=%d\n", c, m, th }' "$USAGE"
fi
# What the stage really used, read from this container's own accounting: the primary keeps it
# next to what the job reserved. Containers a stage starts in its private Docker daemon are
# accounted to that daemon, not here; the "inner used:" line above carries them.
peak=$(cat /sys/fs/cgroup/memory.peak 2>/dev/null || true)
cpu=$(sed -n 's/^usage_usec //p' /sys/fs/cgroup/cpu.stat 2>/dev/null || true)
held=$(sed -n 's/^throttled_usec //p' /sys/fs/cgroup/cpu.stat 2>/dev/null || true)
[ -z "$peak$cpu" ] || log "used: cpu_seconds=$((${cpu:-0} / 1000000)) memory_peak_mb=$((${peak:-0} / 1048576)) throttled_seconds=$((${held:-0} / 1000000))"
exit "$rc"
