#!/usr/bin/env bash
# facilitator.sh — run a verification stage on a primary-facilitator cluster when one is usable
# here, and locally, exactly as before, when it is not.
#
# Copy this file into your project (it has no dependency on the facilitator's repository) and
# call it from the command that verifies a change:
#
#   facilitator.sh run <stage> -- <the command that runs this stage locally …>
#   facilitator.sh status          one line: where a stage would run right now, and why
#
# VERIFY_EXECUTOR chooses:
#   auto (default)   the cluster when a facilitator is usable for this project, else locally;
#                    an infrastructure failure of the cluster also falls back to locally
#   local            always locally; the facilitator is never asked
#   facilitator      the cluster or nothing: not usable is an error, never a silent local run
#
# Exit code: the stage's own, wherever it ran. With VERIFY_EXECUTOR=facilitator: 3 when no
# facilitator is usable, 90-93 when the cluster failed for a reason that is not the stage's.
#
# It speaks contract 1 of the `pf` command. A facilitator that answers with another contract
# number is treated as not usable.
set -euo pipefail

CONTRACT=1
say() { printf '[facilitator] %s\n' "$*" >&2; }

# Prints nothing and returns 0 when a facilitator is usable for this project; otherwise prints
# the reason and returns 1.
facilitator_unusable_reason() {
  local answer
  command -v pf >/dev/null 2>&1 || { echo "no pf command on PATH"; return 1; }
  if ! answer=$(pf discover --json 2>/dev/null); then
    printf '%s' "$answer" | sed -n 's/^ *"reason": "\(.*\)",\{0,1\}$/\1/p' | head -n 1 | grep . || echo "pf discover failed"
    return 1
  fi
  printf '%s' "$answer" | grep -q "\"contract\": $CONTRACT\\b" || { echo "the facilitator speaks another contract than $CONTRACT"; return 1; }
}

cmd_status() {
  local reason
  case ${VERIFY_EXECUTOR:-auto} in
    local) echo "local (VERIFY_EXECUTOR=local)" ;;
    *) if reason=$(facilitator_unusable_reason); then echo "facilitator"; else echo "local ($reason)"; fi ;;
  esac
}

cmd_run() {
  local stage=${1:-} mode=${VERIFY_EXECUTOR:-auto} reason rc=0
  [ -n "$stage" ] && [ "${2:-}" = -- ] && [ $# -ge 3 ] || { say "usage: facilitator.sh run <stage> -- <local command …>"; exit 2; }
  shift 2
  case $mode in auto | local | facilitator) ;; *) say "VERIFY_EXECUTOR must be auto, local or facilitator"; exit 2 ;; esac
  if [ "$mode" = local ]; then exec "$@"; fi
  if ! reason=$(facilitator_unusable_reason); then
    if [ "$mode" = facilitator ]; then say "$stage: not run — $reason"; exit 3; fi
    say "$stage: running locally ($reason)"
    exec "$@"
  fi
  say "$stage: running on the cluster"
  pf run "$stage" || rc=$?
  case $rc in
    9[0-3])
      if [ "$mode" = facilitator ]; then say "$stage: the cluster failed (exit $rc); this is not a verdict on the code"; exit "$rc"; fi
      say "$stage: the cluster failed (exit $rc), not the stage — running locally instead"
      exec "$@" ;;
  esac
  exit "$rc"
}

case ${1:-} in
  run) shift; cmd_run "$@" ;;
  status) cmd_status ;;
  *) say "usage: facilitator.sh run <stage> -- <local command …> | status"; exit 2 ;;
esac
