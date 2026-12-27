#!/usr/bin/env bash
# Build the image a project's test jobs run in, and push it to the cluster registry.
# Normally run through `make` (see `make help`). Design: docs/implementation-plan.md, stage 6.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=scripts/lib/project.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/project.sh"

IMAGES=$STATE/images
SRC=$ROOT/runners/image
CONTEXT=

sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -c1-12; else shasum -a 256 | cut -c1-12; fi; }

# The project's toolchain script (profile: image_setup): a path in the checkout, or next to the
# profile. Prints the file to use; nothing when the profile names none.
setup_script() {
  local value dir
  value=$(pget image_setup)
  [ -n "$value" ] || return 0
  case $value in /* | *..*) die "image_setup must be a relative path without '..': $value" ;; esac
  dir=$(expand_home "$(pget checkout)")
  # The tree a run was asked from holds the commit's own version of the script; the checkout is
  # the fallback for a run started from the make targets.
  if [ -n "${PRIMARY_FACILITATOR_TREE:-}" ] && [ -f "$PRIMARY_FACILITATOR_TREE/$value" ]; then printf '%s' "$PRIMARY_FACILITATOR_TREE/$value"
  elif [ -f "$dir/$value" ]; then printf '%s' "$dir/$value"
  elif [ -f "$PROJECTS/$value" ]; then printf '%s' "$PROJECTS/$value"
  else die "image_setup = $value: no such file in the checkout or in $PROJECTS"; fi
}

# Sets CONTEXT (a temporary build context), BASE, APT, NAME, TAG. The tag is a hash of every
# input, so an unchanged profile always names the same image.
prepare() {
  local setup
  need_project
  command -v docker >/dev/null 2>&1 || die "docker is needed to build images (make primary-check)"
  BASE=$(pget image_base)
  BASE=${BASE:-ubuntu:24.04}
  APT=$(pget toolchain_apt)
  [[ $APT =~ ^[a-z0-9.+\ -]*$ ]] || die "toolchain_apt may only hold package names: $APT"
  setup=$(setup_script)
  CONTEXT=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$CONTEXT'" EXIT
  cp "$SRC/Dockerfile" "$SRC/run-stage.sh" "$CONTEXT/"
  if [ -n "$setup" ]; then cp "$setup" "$CONTEXT/setup.sh"; else printf '#!/bin/sh\n# no project toolchain steps\n' >"$CONTEXT/setup.sh"; fi
  NAME=primary-facilitator/$PROJECT-runner
  TAG=$({ cat "$CONTEXT/Dockerfile" "$CONTEXT/run-stage.sh" "$CONTEXT/setup.sh"; printf '%s\n%s\n' "$BASE" "$APT"; } | sha)
  LOCAL_REF=localhost:$(registry_port)/$NAME:$TAG
}

cmd_image_build() {
  prepare
  if dry; then plan @local "docker build -t $LOCAL_REF   (base $BASE; apt: ${APT:-none}; setup: $(pget image_setup || true))"; return; fi
  if [ "${FORCE:-0}" != 1 ] && docker image inspect "$LOCAL_REF" >/dev/null 2>&1; then
    say "$LOCAL_REF is up to date (FORCE=1 rebuilds)"
  else
    docker build -q -t "$LOCAL_REF" --label "$LABEL.project=$PROJECT" \
      --build-arg "BASE=$BASE" --build-arg "APT_PACKAGES=$APT" "$CONTEXT" >/dev/null ||
      { # The context goes when this ends: keep the last failed one of the project to look at.
        rm -rf "${STATE:?}/image-build-failed/${PROJECT:?}" && mkdir -p "$STATE/image-build-failed" && cp -R "$CONTEXT" "$STATE/image-build-failed/$PROJECT"
        die "the image did not build (Docker's reason is above); try it by hand with: docker build --build-arg 'BASE=$BASE' --build-arg 'APT_PACKAGES=$APT' $STATE/image-build-failed/$PROJECT"
      }
    say "built $LOCAL_REF"
  fi
  mkdir -p "$IMAGES"
  say "$NAME:$TAG" >"$IMAGES/$PROJECT"
  # A run pushes the image itself; the hint is for an operator who built by hand.
  [ -n "${PRIMARY_FACILITATOR_PROFILE:-}" ] || say "Next: make image-push PROJECT=$PROJECT"
}

in_registry() { # NAME TAG
  curl -sf -m 5 -o /dev/null -H 'Accept: application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.oci.image.index.v1+json' \
    "http://localhost:$(registry_port)/v2/$1/manifests/$2"
}

cmd_image_push() {
  prepare
  if dry; then plan @local "docker push $LOCAL_REF   (pods use $REGISTRY_NAME/$NAME:$TAG)"; return; fi
  docker image inspect "$LOCAL_REF" >/dev/null 2>&1 || die "not built yet: make image-build PROJECT=$PROJECT"
  curl -sf -m 5 -o /dev/null "http://localhost:$(registry_port)/v2/" || die "the cluster registry is not answering; run make cluster-registry"
  if in_registry "$NAME" "$TAG"; then say "$NAME:$TAG is already in the registry"
  else
    docker push -q "$LOCAL_REF" >/dev/null
    in_registry "$NAME" "$TAG" || die "pushed, but the registry does not list $NAME:$TAG"
    say "pushed $NAME:$TAG"
  fi
  say "pods use: $REGISTRY_NAME/$NAME:$TAG"
}

cmd_image_list() {
  local f project ref built pushed
  printf '%-20s %-40s %-6s %s\n' PROJECT IMAGE BUILT IN_REGISTRY
  for f in "$IMAGES"/*; do
    [ -f "$f" ] || continue
    project=$(basename "$f") ref=$(cat "$f")
    built=no pushed=no
    ! docker image inspect "localhost:$(registry_port)/$ref" >/dev/null 2>&1 || built=yes
    ! in_registry "${ref%:*}" "${ref##*:}" || pushed=yes
    printf '%-20s %-40s %-6s %s\n' "$project" "$ref" "$built" "$pushed"
  done
}

# Put an image this machine already has into the cluster registry under the project's name, so
# that a job's own Docker daemon can pull it instead of building it or fetching it from outside.
# Every image mirrored for a project is written down (state/mirrors/<project>: "name:tag image"),
# kept by primary-backup. The registry's data is on the primary's disk and cluster-destroy
# removes it, so a cluster formed again starts with an empty registry: AGAIN=1 puts every image
# written down back, from this machine's copies (met: a stage's bases, mirrored once, were built
# again in every run after the cluster was formed again, 3 to 94 minutes each).
mirrors_file() { printf '%s/mirrors/%s' "$STATE" "$PROJECT"; }

# mirror_one IMAGE AS — push one image of this machine to the registry as the project's AS.
mirror_one() {
  local image=$1 as=$2 target
  target=localhost:$(registry_port)/$LABEL/$PROJECT/$as
  if dry; then plan @local "docker tag $image $target; docker push $target; write down $as in $(mirrors_file)"; return; fi
  docker image inspect "$image" >/dev/null 2>&1 || die "no image $image on this machine (docker images)"
  docker tag "$image" "$target"
  docker push -q "$target" >/dev/null
  docker rmi "$target" >/dev/null 2>&1 || true
  mkdir -p "$(dirname "$(mirrors_file)")"
  { awk -v a="$as" '$1 != a' "$(mirrors_file)" 2>/dev/null || true; printf '%s %s\n' "$as" "$image"; } >"$(mirrors_file).$$"
  mv -f "$(mirrors_file).$$" "$(mirrors_file)"
  say "mirrored $image"
  say "in a job: \$PRIMARY_FACILITATOR_REGISTRY/$LABEL/$PROJECT/$as   (pull it, then tag it as the name your stack expects)"
}

cmd_image_mirror() {
  local image=${IMAGE:-} as=${AS:-} missing=0
  need_project
  if ! dry; then curl -sf -m 5 -o /dev/null "http://localhost:$(registry_port)/v2/" || die "the cluster registry is not answering; run make cluster-registry"; fi
  if [ "${AGAIN:-0}" = 1 ]; then
    [ -s "$(mirrors_file)" ] || { say "no image was mirrored for $PROJECT (nothing in $(mirrors_file))"; return 0; }
    while read -r as image; do
      [ -n "$as" ] || continue
      if dry || docker image inspect "$image" >/dev/null 2>&1; then mirror_one "$image" "$as"
      else say "not on this machine any more: $image (for $as); build it again, then make image-mirror IMAGE=$image AS=$as PROJECT=$PROJECT"; missing=$((missing + 1)); fi
    done <"$(mirrors_file)"
    [ "$missing" = 0 ] || die "$missing image(s) could not be mirrored again"
    return 0
  fi
  [ -n "$image" ] || die "usage: make image-mirror IMAGE=<an image on this machine> [AS=<name:tag>] [PROJECT=…]   (AGAIN=1: every image mirrored before)"
  as=${as:-${image##*/}}
  case $as in *:*) ;; *) as=$as:latest ;; esac
  [[ $as =~ ^[a-z0-9][a-z0-9._-]*:[A-Za-z0-9._-]+$ ]] || die "AS must look like name:tag, lowercase: $as"
  mirror_one "$image" "$as"
}

# Removes this machine's copies of the project's older runner images; the current one stays.
cmd_image_prune() {
  local old
  prepare
  old=$(docker images --format '{{.Repository}}:{{.Tag}}' "localhost:$(registry_port)/$NAME" | grep -vxF "$LOCAL_REF" || true)
  [ -n "$old" ] || { say "no older runner image of $PROJECT on this machine"; return 0; }
  if dry; then plan @local "docker rmi $(printf '%s' "$old" | tr '\n' ' ')"; return; fi
  printf '%s\n' "$old" | while read -r ref; do docker rmi "$ref" >/dev/null && say "removed $ref"; done
}

# A project's per-commit image tags in the cluster registry (an `images` stage pushes them as
# primary-facilitator/<project>/<image>:<commit>): remove those of commits older than KEEP_DAYS
# (image_commit_days, default 7). GC=1 then lets the registry free the space; run it when no run
# is pushing.
cmd_image_prune_commits() {
  local days dir args=()
  need_project
  days=$(setting KEEP_DAYS image_commit_days 7)
  [[ $days =~ ^[0-9]+$ ]] || die "KEEP_DAYS must be a number of days: $days"
  dir=$(expand_home "$(pget checkout)")
  [ ! -d "$dir/.git" ] && [ ! -f "$dir/.git" ] || args+=(--repo "$dir")
  [ ! -d "$STATE/sources/$PROJECT/.git" ] || args+=(--repo "$STATE/sources/$PROJECT")
  [ "${REMOVE_UNKNOWN:-0}" != 1 ] || args+=(--remove-unknown)
  ! dry || args+=(--dry-run)
  python3 "$ROOT/scripts/registry-prune.py" --url "${PRIMARY_FACILITATOR_REGISTRY_URL:-http://localhost:$(registry_port)}" \
    --project "$PROJECT" --keep-days "$days" "${args[@]}"
  [ "${GC:-0}" = 1 ] || { say "the space is freed by the registry's garbage collection: run again with GC=1 when no run is pushing"; return 0; }
  if dry; then plan @local "kubectl -n primary-facilitator exec deploy/registry -- registry garbage-collect /etc/docker/registry/config.yml"; return; fi
  kc -n primary-facilitator exec deploy/registry -- registry garbage-collect /etc/docker/registry/config.yml >/dev/null && say "registry garbage collected"
}

case ${1:-} in
  build) cmd_image_build ;;
  prune-commits) cmd_image_prune_commits ;;
  prune) cmd_image_prune ;;
  mirror) cmd_image_mirror ;;
  push) cmd_image_push ;;
  list) cmd_image_list ;;
  *) die "usage: $0 build|push|list|prune|prune-commits|mirror" ;;
esac
