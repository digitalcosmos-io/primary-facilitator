#!/usr/bin/env bash
# primary-facilitator.sh — run a verification stage on a primary-facilitator cluster when one is
# usable here, and locally, exactly as before, when it is not.
#
# Copy this file into your project (it has no dependency on primary-facilitator's repository) and
# call it from the command that verifies a change:
#
#   primary-facilitator.sh run <stage> -- <the command that runs this stage locally …>
#   primary-facilitator.sh status      one line: where a stage would run right now, and why
#   primary-facilitator.sh version     this helper's version and the contract it speaks
#
# PRIMARY_FACILITATOR_MODE chooses:
#   auto (default)   the cluster when a primary-facilitator is usable for this project AND this
#                    tree has nothing uncommitted, else locally; a failure of the cluster itself
#                    also falls back to locally
#   local            always locally; primary-facilitator is never asked
#   cluster          the cluster or nothing: never a silent local run
#
# WHAT RUNS WHERE. The cluster tests a COMMIT (the one this tree is on); the local command tests
# the WORKING TREE. They are the same thing only when nothing is uncommitted, so with uncommitted
# changes `auto` runs locally and says so, and `cluster` refuses.
#
# YOUR OWN TEST LOCK. If your project serialises local test runs with a lock, take it INSIDE the
# local command, not around this helper: a stage on the cluster does not use this machine and
# must not make other sessions wait for it.
#
# EXIT CODE. The stage's own, wherever it ran. 90-99 are never a verdict on the code:
#   90-93  the cluster failed (under `auto` the local command then runs instead)
#   94     `cluster` mode and no usable primary-facilitator, or uncommitted changes
#   95     this helper was called wrongly
#
# INTERRUPTED. If this helper is stopped (Ctrl-C, a time limit) the run CONTINUES on the cluster.
# Its id is on the first line this helper prints; `primary-facilitator wait <id>` follows it to
# its verdict, `primary-facilitator logs <id>` reads it, `primary-facilitator cancel <id>` stops it.
#
# Needs bash 3.2 or later and git. It speaks contract 1 of the `primary-facilitator` command; an
# installation that answers with another contract number is treated as not usable.
set -euo pipefail

KIT_VERSION=0.1.0
CONTRACT=1
NOT_USABLE=94
USAGE=95
say() { printf '[primary-facilitator] %s\n' "$*" >&2; }

# Prints nothing and returns 0 when a primary-facilitator is usable for this project; otherwise
# prints the reason and returns 1. One call; nothing is parsed but three lines.
unusable_reason() {
  local answer contract usable reason
  command -v primary-facilitator >/dev/null 2>&1 || { echo "no primary-facilitator command on PATH"; return 1; }
  answer=$(primary-facilitator discover --field contract,usable,reason 2>/dev/null) || true
  { IFS= read -r contract; IFS= read -r usable; IFS= read -r reason; } <<EOT || true
$answer
EOT
  if [ "$contract" != "$CONTRACT" ]; then
    echo "the installed primary-facilitator speaks contract ${contract:-?}, this helper speaks $CONTRACT"
    return 1
  fi
  [ "$usable" = true ] || { echo "${reason:-primary-facilitator discover gave no reason}"; return 1; }
}

# Is anything uncommitted here (changed, staged or untracked)? Not a git tree: no.
uncommitted() { [ -n "$(git status --porcelain 2>/dev/null || true)" ]; }

cmd_status() {
  local reason
  case ${PRIMARY_FACILITATOR_MODE:-auto} in
    local) echo "local (PRIMARY_FACILITATOR_MODE=local)" ;;
    *)
      if ! reason=$(unusable_reason); then echo "local ($reason)"
      elif uncommitted; then echo "local (uncommitted changes: the cluster would test the last commit, not this tree)"
      else echo "cluster"; fi ;;
  esac
}

cmd_run() {
  local stage=${1:-} mode=${PRIMARY_FACILITATOR_MODE:-auto} reason rc=0 id=''
  if [ -z "$stage" ] || [ "${2:-}" != -- ] || [ $# -lt 3 ]; then
    say "usage: primary-facilitator.sh run <stage> -- <local command …>"
    exit "$USAGE"
  fi
  shift 2
  case $mode in auto | local | cluster) ;; *) say "PRIMARY_FACILITATOR_MODE must be auto, local or cluster"; exit "$USAGE" ;; esac
  if [ "$mode" = local ]; then exec "$@"; fi

  reason=''
  if ! reason=$(unusable_reason); then :
  elif uncommitted; then reason="uncommitted changes: the cluster would test the last commit, not this tree"
  fi
  if [ -n "$reason" ]; then
    if [ "$mode" = cluster ]; then say "$stage: not run — $reason"; exit "$NOT_USABLE"; fi
    say "$stage: running locally ($reason)"
    exec "$@"
  fi

  id=$(primary-facilitator run "$stage" --detach --field run) || rc=$?
  if [ "$rc" = 0 ] && [ -n "$id" ]; then
    say "$stage: run $id on the cluster"
    trap 'say "$stage: interrupted — run $id continues on the cluster: primary-facilitator wait $id | logs $id | cancel $id"; exit 130' INT TERM
    primary-facilitator wait "$id" || rc=$?
    trap - INT TERM
  elif [ "$rc" = 0 ]; then
    rc=93
  fi
  case $rc in
    9[0-9])
      if [ "$mode" = cluster ]; then say "$stage: the cluster failed (exit $rc); this is not a verdict on the code"; exit "$rc"; fi
      say "$stage: the cluster failed (exit $rc), not the stage — running locally instead"
      exec "$@" ;;
  esac
  exit "$rc"
}

case ${1:-} in
  run) shift; cmd_run "$@" ;;
  status) cmd_status ;;
  version) echo "primary-facilitator.sh $KIT_VERSION (contract $CONTRACT)" ;;
  *) say "usage: primary-facilitator.sh run <stage> -- <local command …> | status | version"; exit "$USAGE" ;;
esac
