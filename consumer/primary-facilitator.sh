#!/usr/bin/env bash
# primary-facilitator.sh — run a verification stage on a primary-facilitator cluster when one is usable
# here, and locally, exactly as before, when it is not.
#
# Copy this file into your project (it has no dependency on primary-facilitator's repository) and
# call it from the command that verifies a change:
#
#   primary-facilitator.sh run <stage> -- <the command that runs this stage locally …>
#   primary-facilitator.sh status          one line: where a stage would run right now, and why
#
# PRIMARY_FACILITATOR_MODE chooses:
#   auto (default)   the cluster when a primary-facilitator is usable for this project, else locally;
#                    an infrastructure failure of the cluster also falls back to locally
#   local            always locally; primary-facilitator is never asked
#   cluster          the cluster or nothing: not usable is an error, never a silent local run
#
# Exit code: the stage's own, wherever it ran. With PRIMARY_FACILITATOR_MODE=cluster: 3 when no
# primary-facilitator is usable, 90-93 when the cluster failed for a reason that is not the stage's.
#
# It speaks contract 1 of the `primary-facilitator` command. A facilitator that answers with another contract
# number is treated as not usable.
set -euo pipefail

CONTRACT=1
say() { printf '[primary-facilitator] %s\n' "$*" >&2; }

# Prints nothing and returns 0 when a primary-facilitator is usable for this project; otherwise prints
# the reason and returns 1.
unusable_reason() {
  local answer
  command -v primary-facilitator >/dev/null 2>&1 || { echo "no primary-facilitator command on PATH"; return 1; }
  if ! answer=$(primary-facilitator discover --json 2>/dev/null); then
    printf '%s' "$answer" | sed -n 's/^ *"reason": "\(.*\)",\{0,1\}$/\1/p' | head -n 1 | grep . || echo "primary-facilitator discover failed"
    return 1
  fi
  printf '%s' "$answer" | grep -q "\"contract\": $CONTRACT\\b" || { echo "the installed primary-facilitator speaks another contract than $CONTRACT"; return 1; }
}

cmd_status() {
  local reason
  case ${PRIMARY_FACILITATOR_MODE:-auto} in
    local) echo "local (PRIMARY_FACILITATOR_MODE=local)" ;;
    *) if reason=$(unusable_reason); then echo "cluster"; else echo "local ($reason)"; fi ;;
  esac
}

cmd_run() {
  local stage=${1:-} mode=${PRIMARY_FACILITATOR_MODE:-auto} reason rc=0
  [ -n "$stage" ] && [ "${2:-}" = -- ] && [ $# -ge 3 ] || { say "usage: primary-facilitator.sh run <stage> -- <local command …>"; exit 2; }
  shift 2
  case $mode in auto | local | cluster) ;; *) say "PRIMARY_FACILITATOR_MODE must be auto, local or cluster"; exit 2 ;; esac
  if [ "$mode" = local ]; then exec "$@"; fi
  if ! reason=$(unusable_reason); then
    if [ "$mode" = cluster ]; then say "$stage: not run — $reason"; exit 3; fi
    say "$stage: running locally ($reason)"
    exec "$@"
  fi
  say "$stage: running on the cluster"
  primary-facilitator run "$stage" || rc=$?
  case $rc in
    9[0-3])
      if [ "$mode" = cluster ]; then say "$stage: the cluster failed (exit $rc); this is not a verdict on the code"; exit "$rc"; fi
      say "$stage: the cluster failed (exit $rc), not the stage — running locally instead"
      exec "$@" ;;
  esac
  exit "$rc"
}

case ${1:-} in
  run) shift; cmd_run "$@" ;;
  status) cmd_status ;;
  *) say "usage: primary-facilitator.sh run <stage> -- <local command …> | status"; exit 2 ;;
esac
