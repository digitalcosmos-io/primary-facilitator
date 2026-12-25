#!/usr/bin/env bash
# primary-facilitator.sh — run a verification stage on a primary-facilitator cluster when one is
# usable here, and locally, exactly as before, when it is not.
#
# Copy this file into your project (it has no dependency on primary-facilitator's repository) and
# call it from the command that verifies a change:
#
#   primary-facilitator.sh run [--offload LEVEL] [--priority new|fix|land] <stage> -- <the command
#                                      that runs this stage locally …>
#   primary-facilitator.sh run-all [--offload LEVEL] [--priority P] <stage> '<local command>'
#                                      [<stage> '<local command>' …]
#                                      several stages of this commit at once, each as `run` would;
#                                      one verdict line per stage, then the first failing code
#   primary-facilitator.sh pipeline [--offload LEVEL] [--priority P] -- <local command …>
#                                      this commit through a pipeline of the project: its stack
#                                      divided among the cluster's nodes and pipeline_stages run
#                                      against it; waits its turn. Decided as a stage named
#                                      "pipeline" that is heavy unless stage.pipeline.offload says
#                                      otherwise; no pipeline on the cluster falls back as `run` does
#   primary-facilitator.sh status [--offload LEVEL] [--priority P] [<stage>]
#                                      one line: where a stage would run right now, and why
#   primary-facilitator.sh stop …      primary-facilitator stop, as it stands: stops a run this
#                                      session started, and no other (stop RUN [--requeue] | --mine)
#   primary-facilitator.sh version     this helper's version and the contract it speaks
#
# HOW MUCH GOES TO THE CLUSTER is a level, from nothing to everything:
#   off      nothing; primary-facilitator is never asked
#   landing  only a run made with the landing priority (--priority land)
#   heavy    also the stages the project marks heavy
#   busy     also every other stage, while this machine is loaded
#   all      every stage; a failure of the cluster itself falls back to locally (the default)
#   only     every stage, the cluster or nothing: never a silent local run
#
# The level is the first of these that is set:
#   --offload LEVEL                    on this call; overrules everything below, a stage's
#                                      `never` included when LEVEL is all or only
#   PRIMARY_FACILITATOR_OFFLOAD=LEVEL  for a session
#   PRIMARY_FACILITATOR_MODE           the earlier switch: local = off, auto = all, cluster = only
#   this machine's own level           `primary-facilitator policy set offload LEVEL`
#   offload = LEVEL                    in the project's .primary-facilitator/project.conf
#
# A stage says in the same file where it belongs:
#   stage.<name>.offload = never    always locally (a check shorter than sending it away)
#   stage.<name>.offload = heavy    to the cluster from level heavy up
#   stage.<name>.offload = always   to the cluster at every level but off
#   stage.<name>.offload = only     the cluster or nothing, as level only is for every stage: no
#                                   local run when the cluster cannot be used, and at level off
#                                   not run at all (exit 94) unless --offload off is on the call.
#                                   For a stage too heavy for the machine it would fall back on.
#                                   A machine with no primary-facilitator command runs it locally,
#                                   as every stage: the mark is for machines that have a cluster.
#   (not set)                       to the cluster from level busy up
#
# "Loaded" is the one-minute load per core at or above offload_busy_load in that file, or
# PRIMARY_FACILITATOR_BUSY_LOAD (default 0.7).
#
# WHAT RUNS WHERE. The cluster tests a COMMIT (the one this tree is on); the local command tests
# the WORKING TREE. They are the same thing only when nothing is uncommitted, so with uncommitted
# changes every level but `only` runs locally and says so, and `only` refuses.
#
# YOUR OWN TEST LOCK. If your project serialises local test runs with a lock, take it INSIDE the
# local command, not around this helper: a stage on the cluster does not use this machine and
# must not make other sessions wait for it.
#
# EXIT CODE. The stage's own, wherever it ran. 90-99 are never a verdict on the code:
#   90-93  the cluster failed (below level `only` the local command then runs instead)
#   94     level `only`, or a stage marked only, and no usable primary-facilitator or uncommitted
#          changes; or a stage marked only at level off
#   95     this helper was called wrongly
#
#   97     the run was stopped by the session that started it: never followed by a local run, at
#          any level, since it was stopped on purpose
#
# INTERRUPTED. If this helper is stopped (Ctrl-C, a time limit) the run CONTINUES on the cluster.
# Its id is on the first line this helper prints; `primary-facilitator wait <id>` follows it to
# its verdict, `primary-facilitator logs <id>` reads it, `primary-facilitator stop <id>` stops it.
#
# Needs bash 3.2 or later and git. It speaks contract 1 of the `primary-facilitator` command; an
# installation that answers with another contract number is treated as not usable.
set -euo pipefail

KIT_VERSION=0.2.8
CONTRACT=1
NOT_USABLE=94
USAGE=95
say() { printf '[primary-facilitator] %s\n' "$*" >&2; }

# newer A B — is version A later than B? Numbers compared part by part (0.2.10 after 0.2.9).
newer() {
  awk -v a="$1" -v b="$2" 'BEGIN { n = split(a, x, "."); m = split(b, y, "."); if (m > n) n = m
    for (i = 1; i <= n; i++) if (x[i] + 0 != y[i] + 0) exit !(x[i] + 0 > y[i] + 0)
    exit 1 }'
}

# kit_note SHIPPED — one line when the installed primary-facilitator ships a later kit than this
# copy: a copy is the project's own, and nothing else would tell it that a newer one exists. An
# installation from before the kit was named in discover answers nothing, and so does this.
kit_note() {
  [ -n "$1" ] && newer "$1" "$KIT_VERSION" || return 0
  say "this copy of the kit is $KIT_VERSION; the installed primary-facilitator ships $1: primary-facilitator project kit brings it up to date (its README, Kit versions, says what changed)"
}

# Prints nothing and returns 0 when a primary-facilitator is usable for this project; otherwise
# prints the reason and returns 1. One call, which may cross the network to a primary and take
# seconds: whatever else the helper wants to know of the installation is asked in it. Nothing is
# parsed but four lines. KIT_NOTE=1 (status) also says, on stderr, when the kit is behind.
unusable_reason() {
  local answer contract usable reason shipped err
  command -v primary-facilitator >/dev/null 2>&1 || { echo "no primary-facilitator command on PATH"; return 1; }
  err=$(mktemp "${TMPDIR:-/tmp}/primary-facilitator.XXXXXX")
  answer=$(primary-facilitator discover --field contract,usable,reason,kit.shipped 2>"$err") || true
  { IFS= read -r contract; IFS= read -r usable; IFS= read -r reason; IFS= read -r shipped; } <<EOT || true
$answer
EOT
  # No answer at all is not a version mismatch: say what discover said instead (a primary that
  # cannot be reached, for one).
  if [ -z "$contract" ]; then
    reason=$(sed -n '/./{s/^primary-facilitator: //;p;q;}' "$err")
    rm -f "$err"
    echo "${reason:-primary-facilitator discover gave no answer}"
    return 1
  fi
  rm -f "$err"
  [ "${KIT_NOTE:-0}" = 0 ] || kit_note "$shipped"
  if [ "$contract" != "$CONTRACT" ]; then
    echo "the installed primary-facilitator speaks contract ${contract:-?}, this helper speaks $CONTRACT"
    return 1
  fi
  [ "$usable" = true ] || { echo "${reason:-primary-facilitator discover gave no reason}"; return 1; }
}

# Is anything uncommitted here (changed, staged or untracked)? Not a git tree: no.
uncommitted() { [ -n "$(git status --porcelain 2>/dev/null || true)" ]; }

# manifest KEY — the value of KEY in this tree's manifest; nothing when there is none.
manifest() {
  local top
  top=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
  [ -f "$top/.primary-facilitator/project.conf" ] || return 0
  awk -v k="$1" '{ line = $0; sub(/^[ \t]+/, "", line)
    if (index(line, k) == 1) { rest = substr(line, length(k) + 1)
      if (rest ~ /^[ \t]*=/) { sub(/^[ \t]*=[ \t]*/, "", rest); sub(/[ \t\r]+$/, "", rest); v = rest } } }
    END { print v }' "$top/.primary-facilitator/project.conf"
}

is_level() { case $1 in off | landing | heavy | busy | all | only) return 0 ;; esac; return 1; }

# The one-minute load of this machine per core.
load_per_core() {
  local load cores
  load=$(LC_ALL=C uptime 2>/dev/null | sed -n 's/.*load averages*: *\([0-9.]*\).*/\1/p')
  cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
  awk -v l="${load:-0}" -v n="${cores:-1}" 'BEGIN { printf "%.2f", l / (n > 0 ? n : 1) }'
}

# level — sets LEVEL, FROM (where it was set) and FORCED (1: on this call). OFFLOAD_FLAG is --offload.
level() {
  local m
  FORCED=0
  if [ -n "$OFFLOAD_FLAG" ]; then LEVEL=$OFFLOAD_FLAG FROM="--offload $OFFLOAD_FLAG" FORCED=1
  elif [ -n "${PRIMARY_FACILITATOR_OFFLOAD:-}" ]; then LEVEL=$PRIMARY_FACILITATOR_OFFLOAD FROM="PRIMARY_FACILITATOR_OFFLOAD=$LEVEL"
  elif [ -n "${PRIMARY_FACILITATOR_MODE:-}" ]; then
    FROM="PRIMARY_FACILITATOR_MODE=$PRIMARY_FACILITATOR_MODE"
    case $PRIMARY_FACILITATOR_MODE in
      local) LEVEL=off ;; auto) LEVEL=all ;; cluster) LEVEL=only ;;
      *) say "PRIMARY_FACILITATOR_MODE must be auto, local or cluster"; exit "$USAGE" ;;
    esac
  else
    # A level a person set for this machine (primary-facilitator policy set offload …) comes
    # before the manifest's: it is asked of the installed command, which reads a file and
    # contacts nothing. No command, or one that knows no policy, sets none.
    m=$(command -v primary-facilitator >/dev/null 2>&1 && primary-facilitator policy get offload 2>/dev/null || true)
    if [ -n "$m" ]; then LEVEL=$m FROM="this machine's setting: primary-facilitator policy set offload $m"
    else
      m=$(manifest offload)
      if [ -n "$m" ]; then LEVEL=$m FROM="offload = $m in the manifest"; else LEVEL=all FROM='the default'; fi
    fi
  fi
  is_level "$LEVEL" || { say "the offload level must be off, landing, heavy, busy, all or only, not '$LEVEL' ($FROM)"; exit "$USAGE"; }
  case $PRIORITY in '' | new | fix | land) ;; *) say "the priority must be new, fix or land, not '$PRIORITY'"; exit "$USAGE" ;; esac
}

# decide STAGE [CLASS] — sets WHERE (cluster | local | nowhere), WHY, and STRICT (1: no local run
# when the cluster cannot be used), from the level and what the stage says; CLASS is the stage's
# mark when the manifest gives none.
decide() {
  local stage=$1 class='' limit load
  [ -z "$stage" ] || class=$(manifest "stage.$stage.offload")
  class=${class:-${2:-}}
  case $class in '' | never | heavy | always | only) ;; *) say "stage.$stage.offload must be never, heavy, always or only, not '$class'"; exit "$USAGE" ;; esac
  STRICT=0
  [ "$LEVEL" != only ] || STRICT=1
  WHERE=local WHY="offload is $LEVEL: $FROM"
  # The cluster or nothing: a fallback on this machine is what the stage is marked to avoid. Only
  # a person asking on this call for a local run gets one. A machine without primary-facilitator
  # has nowhere else to send it: the mark ships in the project to every contributor, and one
  # without a cluster runs the stage as before.
  if [ "$class" = only ]; then
    if ! command -v primary-facilitator >/dev/null 2>&1; then
      WHY="no primary-facilitator command on PATH; stage.$stage.offload = only holds only where there is a cluster to send it to"
      return 0
    fi
    if [ "$LEVEL" = off ]; then
      if [ "$FORCED" = 1 ]; then WHY="$FROM overrules stage.$stage.offload = only"
      else WHERE=nowhere WHY="stage.$stage.offload = only and offload is off ($FROM); --offload off on the call runs it here anyway"; fi
      return 0
    fi
    WHERE=cluster WHY="stage.$stage.offload = only" STRICT=1
    return 0
  fi
  [ "$LEVEL" = off ] && return 0
  if [ "$class" = never ]; then
    case $FORCED$LEVEL in 1all | 1only) WHERE=cluster WHY="$FROM overrules stage.$stage.offload = never" ;; *) WHY="stage.$stage.offload = never" ;; esac
    return 0
  fi
  case $LEVEL in all | only) WHERE=cluster WHY="offload is $LEVEL: $FROM"; return 0 ;; esac
  if [ "$class" = always ]; then WHERE=cluster WHY="stage.$stage.offload = always"; return 0; fi
  if [ "$PRIORITY" = land ]; then WHERE=cluster WHY='a landing run'; return 0; fi
  if [ "$LEVEL" = landing ]; then WHY="offload is landing ($FROM) and this is not a landing run"; return 0; fi
  if [ "$class" = heavy ]; then WHERE=cluster WHY="stage.$stage.offload = heavy"; return 0; fi
  if [ "$LEVEL" = heavy ]; then WHY="offload is heavy ($FROM) and the stage is not marked heavy"; return 0; fi
  limit=${PRIMARY_FACILITATOR_BUSY_LOAD:-$(manifest offload_busy_load)}
  limit=${limit:-0.7} load=$(load_per_core)
  if awk -v a="$load" -v t="$limit" 'BEGIN { exit !(a + 0 >= t + 0) }'; then WHERE=cluster WHY="this machine is loaded: $load per core, limit $limit"
  else WHY="offload is busy ($FROM) and this machine is not loaded: $load per core, limit $limit"; fi
}

# options ARGS… — takes --offload and --priority off the front; the rest is left in REST.
options() {
  OFFLOAD_FLAG='' PRIORITY=${PRIMARY_FACILITATOR_PRIORITY:-}
  while [ $# -gt 0 ]; do
    case $1 in
      --offload) [ $# -ge 2 ] || { say "--offload needs a level"; exit "$USAGE"; }; OFFLOAD_FLAG=$2; shift 2 ;;
      --offload=*) OFFLOAD_FLAG=${1#*=}; shift ;;
      --priority) [ $# -ge 2 ] || { say "--priority needs new, fix or land"; exit "$USAGE"; }; PRIORITY=$2; shift 2 ;;
      --priority=*) PRIORITY=${1#*=}; shift ;;
      *) break ;;
    esac
  done
  REST=("$@")
}

cmd_status() {
  local reason KIT_NOTE=1
  options "$@"
  level
  # The same decision the verb makes: a pipeline is heavy unless the manifest marks it otherwise.
  if [ "${REST[0]:-}" = pipeline ]; then decide pipeline heavy; else decide "${REST[0]:-}"; fi
  if [ "$WHERE" = nowhere ]; then echo "not run ($WHY)"
  elif [ "$WHERE" = local ]; then echo "local ($WHY)"
  elif ! reason=$(unusable_reason); then if [ "$STRICT" = 1 ]; then echo "not run ($reason; $WHY)"; else echo "local ($reason)"; fi
  elif uncommitted; then if [ "$STRICT" = 1 ]; then echo "not run (uncommitted changes: the cluster would test the last commit, not this tree; $WHY)"; else echo "local (uncommitted changes: the cluster would test the last commit, not this tree)"; fi
  elif [ "$LEVEL" = all ] && [ "$FORCED" = 0 ] && [ "$FROM" = 'the default' ]; then echo "cluster"
  else echo "cluster ($WHY)"; fi
}

cmd_run() {
  local stage reason rc=0 id='' strict follower
  options "$@"
  set -- ${REST[@]+"${REST[@]}"}
  stage=${1:-}
  if [ -z "$stage" ] || [ "${2:-}" != -- ] || [ $# -lt 3 ]; then
    say "usage: primary-facilitator.sh run [--offload LEVEL] [--priority new|fix|land] <stage> -- <local command …>"
    exit "$USAGE"
  fi
  shift 2
  level
  decide "$stage"
  if [ "$WHERE" = nowhere ]; then say "$stage: not run — $WHY"; exit "$NOT_USABLE"; fi
  if [ "$WHERE" = local ]; then
    case $LEVEL:$WHY in off:*overrules*) say "$stage: running locally ($WHY)" ;; off:*) ;; *) say "$stage: running locally ($WHY)" ;; esac
    exec "$@"
  fi
  strict=$STRICT

  reason=''
  if ! reason=$(unusable_reason); then :
  elif uncommitted; then reason="uncommitted changes: the cluster would test the last commit, not this tree"
  fi
  if [ -n "$reason" ]; then
    if [ "$strict" = 1 ]; then say "$stage: not run — $reason"; exit "$NOT_USABLE"; fi
    say "$stage: running locally ($reason)"
    exec "$@"
  fi

  id=$(primary-facilitator run "$stage" --detach --field run ${PRIORITY:+--priority "$PRIORITY"}) || rc=$?
  if [ "$rc" = 0 ] && [ -n "$id" ]; then
    say "$stage: run $id on the cluster"
    # Followed in the background: bash runs a trap only once its foreground command ends, so a
    # follower in the foreground would hold a stop until the run itself ended. In a process group
    # of its own, so a stop ends all of it (the log stream under it too), and without the
    # terminal's input, which a background group would stop on. Being apart, it is ended only
    # by the trap below: a hang-up of the caller (a dropped SSH session) is trapped too, but a
    # KILL of the caller's group cannot be, and leaves the follower until its run ends.
    set -m
    primary-facilitator wait "$id" </dev/null &
    follower=$!
    set +m
    trap 'kill -TERM -- "-$follower" 2>/dev/null; say "$stage: interrupted — run $id continues on the cluster: primary-facilitator wait $id | logs $id | stop $id"; exit 130' INT TERM HUP
    wait "$follower" || rc=$?
    trap - INT TERM HUP
  elif [ "$rc" = 0 ]; then
    rc=93
  fi
  case $rc in
    97) say "$stage: run $id was stopped by the session that started it, or as abandoned; this is not a verdict on the code, and nothing runs locally instead"; exit 97 ;;
    9[0-9])
      if [ "$strict" = 1 ]; then say "$stage: the cluster failed (exit $rc); this is not a verdict on the code"; exit "$rc"; fi
      say "$stage: the cluster failed (exit $rc), not the stage — running locally instead"
      exec "$@" ;;
  esac
  exit "$rc"
}

# pipeline: as run, but the commit goes through a pipeline (primary-facilitator pipeline request),
# which waits its turn in the primary's queue and exits with the pipeline's verdict.
cmd_pipeline() {
  local reason rc=0 strict
  options "$@"
  set -- ${REST[@]+"${REST[@]}"}
  if [ "${1:-}" != -- ] || [ $# -lt 2 ]; then
    say "usage: primary-facilitator.sh pipeline [--offload LEVEL] [--priority new|fix|land] -- <local command …>"
    exit "$USAGE"
  fi
  shift
  level
  decide pipeline heavy
  if [ "$WHERE" = nowhere ]; then say "pipeline: not run — $WHY"; exit "$NOT_USABLE"; fi
  if [ "$WHERE" = local ]; then
    case $LEVEL:$WHY in off:*overrules*) say "pipeline: running locally ($WHY)" ;; off:*) ;; *) say "pipeline: running locally ($WHY)" ;; esac
    exec "$@"
  fi
  strict=$STRICT
  reason=''
  if ! reason=$(unusable_reason); then :
  elif uncommitted; then reason="uncommitted changes: the cluster would test the last commit, not this tree"
  fi
  if [ -n "$reason" ]; then
    if [ "$strict" = 1 ]; then say "pipeline: not run — $reason"; exit "$NOT_USABLE"; fi
    say "pipeline: running locally ($reason)"
    exec "$@"
  fi
  say "pipeline: this commit through a pipeline of the cluster (waits its turn)"
  trap 'say "pipeline: interrupted — the request continues on the primary: primary-facilitator pipeline wait | pipeline cancel"; exit 130' INT TERM HUP
  primary-facilitator pipeline request || rc=$?
  trap - INT TERM HUP
  case $rc in
    9[0-9])
      if [ "$strict" = 1 ]; then say "pipeline: not run on the cluster (exit $rc); this is not a verdict on the code"; exit "$rc"; fi
      say "pipeline: the cluster could not run it (exit $rc), not the code — running locally instead"
      exec "$@" ;;
  esac
  exit "$rc"
}

# run-all: several stages of this commit at once, each decided, run and fallen back as `run`
# does, in a helper of its own; one verdict line per stage, then the first failing stage's code.
cmd_run_all() {
  local self pids='' stages='' rc first=0 stage pid failed=''
  options "$@"
  set -- ${REST[@]+"${REST[@]}"}
  if [ $# -lt 2 ] || [ $(($# % 2)) != 0 ]; then
    say "usage: primary-facilitator.sh run-all [--offload LEVEL] [--priority new|fix|land] <stage> '<local command>' [<stage> '<local command>' …]"
    exit "$USAGE"
  fi
  self=${BASH_SOURCE[0]}
  while [ $# -gt 0 ]; do
    case $1 in '' | *[!A-Za-z0-9_-]*) say "a stage name may hold letters, digits, - and _, not '$1'"; exit "$USAGE" ;; esac
    case " $stages " in *" $1 "*) say "stage $1 is named twice"; exit "$USAGE" ;; esac
    stages="$stages $1"
    shift 2
  done
  set -- ${REST[@]+"${REST[@]}"}
  # Each stage in a process group of its own, so a stop reaches all of it, a local command too:
  # a background job of a script would otherwise ignore the terminal's Ctrl-C. No stage reads the
  # terminal: in a group of its own it would be stopped (SIGTTIN) and run-all would never end.
  set -m
  while [ $# -gt 0 ]; do
    bash "$self" run ${OFFLOAD_FLAG:+--offload "$OFFLOAD_FLAG"} ${PRIORITY:+--priority "$PRIORITY"} "$1" -- bash -c "$2" </dev/null &
    pids="$pids $!"
    shift 2
  done
  set +m  # the groups stay; job control's own "Terminated" lines do not
  # Stopped: each helper says for itself that its run continues on the cluster.
  # shellcheck disable=SC2086
  trap 'for pid in $pids; do kill -TERM -- "-$pid" 2>/dev/null; done; wait; exit 130' INT TERM HUP
  # shellcheck disable=SC2086 # names checked above: no spaces, no patterns
  set -- $stages
  for pid in $pids; do
    stage=$1; shift
    rc=0; wait "$pid" || rc=$?
    if [ "$rc" = 0 ]; then say "$stage: passed"
    elif [ "$rc" = 97 ]; then say "$stage: stopped (exit 97), no verdict"; failed="$failed $stage"; [ "$first" != 0 ] || first=$rc
    else say "$stage: failed (exit $rc)"; failed="$failed $stage"; [ "$first" != 0 ] || first=$rc; fi
  done
  trap - INT TERM HUP
  [ -z "$failed" ] || say "failed:$failed"
  exit "$first"
}

case ${1:-} in
  run) shift; cmd_run "$@" ;;
  run-all) shift; cmd_run_all "$@" ;;
  pipeline) shift; cmd_pipeline "$@" ;;
  status) shift; cmd_status "$@" ;;
  stop)
    shift
    command -v primary-facilitator >/dev/null 2>&1 || { say "no primary-facilitator command on PATH"; exit "$NOT_USABLE"; }
    exec primary-facilitator stop "$@" ;;
  version) echo "primary-facilitator.sh $KIT_VERSION (contract $CONTRACT)" ;;
  *) say "usage: primary-facilitator.sh run [--offload LEVEL] [--priority new|fix|land] <stage> -- <local command …> | run-all [--offload LEVEL] [--priority P] <stage> '<local command>' … | pipeline [--offload LEVEL] -- <local command …> | status [<stage>] | stop <run> | version"; exit "$USAGE" ;;
esac
