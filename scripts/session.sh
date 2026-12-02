#!/usr/bin/env bash
# Agent sessions on this machine that outlive the terminal they were started from: the operator
# logs in over SSH, starts one, detaches, and comes back to it later. Only tmux sessions this
# tool started are listed or stopped. What a session works on is the operator's and the
# project's business; nothing here chooses work.
# Normally run through `make` (see `make help`). Procedure: docs/runbooks/08-operator-machines.md
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=scripts/lib/project.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/project.sh"

PREFIX=primary-facilitator-
TMUX_BIN=${PRIMARY_FACILITATOR_TMUX:-tmux}

need_tmux() { have "${TMUX_BIN%% *}" || die "tmux is needed for sessions: sudo apt-get install -y tmux"; }
need_session() {
  [ -n "${NAME:-}" ] || die "add NAME=<the session's name>"
  [[ $NAME =~ ^[a-z0-9][a-z0-9-]{0,40}$ ]] || die "NAME must be lowercase letters, digits and '-': $NAME"
}
mine() { $TMUX_BIN list-sessions -F '#{session_name} #{session_created} #{session_attached} #{pane_current_path}' 2>/dev/null | awk -v p="$PREFIX" 'index($1, p) == 1' || true; }

cmd_session_start() {
  need_session
  need_project
  local dir cli
  dir=$(expand_home "$(pget checkout)")
  dir=${DIR:-$dir}
  cli=$(setting AGENT_CLI agent_cli claude)
  [ -d "$dir" ] || die "no directory $dir: set checkout in the project's profile, or add DIR=<a checkout or worktree>"
  if dry; then plan @local "tmux new-session -d -s $PREFIX$NAME -c $dir $cli${PROMPT:+ <the prompt>}"; return; fi
  need_tmux
  ! $TMUX_BIN has-session -t "=$PREFIX$NAME" 2>/dev/null || die "a session named $NAME is running: make session-attach NAME=$NAME"
  if [ -n "${PROMPT:-}" ]; then $TMUX_BIN new-session -d -s "$PREFIX$NAME" -c "$dir" "$cli" "$PROMPT"
  else $TMUX_BIN new-session -d -s "$PREFIX$NAME" -c "$dir" "$cli"; fi
  say "session $NAME started in $dir ($cli); it keeps running when you log out"
  say "Open it: make session-attach NAME=$NAME   (leave it running with Ctrl-b d)"
}

cmd_session_list() {
  if dry; then plan @local "read-only: tmux sessions named $PREFIX*"; return; fi
  printf '%-24s %-10s %-9s %s\n' SESSION MINUTES ATTACHED DIRECTORY
  have "${TMUX_BIN%% *}" || return 0
  mine | awk -v p="$PREFIX" -v now="$(date +%s)" '{ printf "%-24s %-10d %-9s %s\n", substr($1, length(p) + 1), (now - $2) / 60, ($3 > 0 ? "yes" : "no"), $4 }'
}

cmd_session_attach() {
  need_session
  if dry; then plan @local "tmux attach -t $PREFIX$NAME"; return; fi
  need_tmux
  $TMUX_BIN has-session -t "=$PREFIX$NAME" 2>/dev/null || die "no session named $NAME (make session-list)"
  exec $TMUX_BIN attach -t "=$PREFIX$NAME"
}

cmd_session_stop() {
  need_session
  if dry; then plan @local "tmux kill-session -t $PREFIX$NAME"; return; fi
  need_tmux
  $TMUX_BIN has-session -t "=$PREFIX$NAME" 2>/dev/null || die "no session named $NAME (make session-list)"
  confirm "Stop session $NAME and whatever it is doing?"
  $TMUX_BIN kill-session -t "=$PREFIX$NAME"
  say "session $NAME stopped"
}

case ${1:-} in
  start) cmd_session_start ;;
  list) cmd_session_list ;;
  attach) cmd_session_attach ;;
  stop) cmd_session_stop ;;
  *) die "usage: $0 start|list|attach|stop" ;;
esac
