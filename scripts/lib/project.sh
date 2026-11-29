# shellcheck shell=bash
# shellcheck disable=SC2034
# Shared by the scripts that act on one registered project. Sourced after lib/common.sh.

PROJECTS=$LOCAL/projects
SECRETS=$LOCAL/secrets
PROFILE_EXAMPLE=$ROOT/config/project.example.conf
PROJECT=${PROJECT:-}
PROFILE=

expand_home() { case $1 in \~/*) printf '%s/%s' "$HOME" "${1#\~/}" ;; *) printf '%s' "$1" ;; esac; }
pget() { conf_get "$1" "$PROFILE"; }

# Sets PROJECT and PROFILE. With one registered project, PROJECT= may be left out.
need_project() {
  local found
  if [ -z "$PROJECT" ]; then
    found=$(find "$PROJECTS" -maxdepth 1 -name '*.conf' 2>/dev/null | sort || true)
    [ -n "$found" ] || die "no project registered; start with: make project-add NAME=… CHECKOUT=…"
    [ "$(printf '%s\n' "$found" | wc -l)" -eq 1 ] || die "several projects are registered: add PROJECT=<name>"
    PROJECT=$(basename "$found" .conf)
  fi
  PROFILE=$PROJECTS/$PROJECT.conf
  [ -f "$PROFILE" ] || die "no profile $PROFILE; see make project-list"
}

