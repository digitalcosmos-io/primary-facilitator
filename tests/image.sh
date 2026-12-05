#!/usr/bin/env bash
# Test of image-build and of the stage runner inside the image, against a throwaway repository.
# Needs Docker and network access for the base image. Pushes nothing; removes what it builds.
# shellcheck disable=SC2016  # commands meant to expand inside the job, not here
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
CO=$PRIMARY_FACILITATOR_LOCAL_DIR/checkout
P=$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf
IMG=

cleanup() {
  [ -z "$IMG" ] || docker rmi -f "$IMG" >/dev/null 2>&1 || true
  rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR"
}
trap cleanup EXIT

mkdir -p "$CO"
git -C "$CO" init -q -b main
git -C "$CO" remote add origin https://example.invalid/example-org/example-project.git
# shellcheck disable=SC2016
printf 'hello:\n\t@echo "tool: $$(example-tool)"; echo "size: $$PRIMARY_FACILITATOR_SIZE"; cat app/.env\nbroken:\n\t@exit 7\n' >"$CO/Makefile"
printf 'app/.env\n' >"$CO/.gitignore"
printf '#!/bin/sh\nprintf "#!/bin/sh\\necho from-setup\\n" > /usr/local/bin/example-tool\nchmod 755 /usr/local/bin/example-tool\n' >"$CO/image-setup.sh"
git -C "$CO" add -A
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -m init
REF=$(git -C "$CO" rev-parse HEAD)
chmod -R a+rX "$CO"

make -s project-add NAME=example-project CHECKOUT="$CO" >/dev/null
sed -i.bak 's|^image_setup =.*|image_setup = image-setup.sh|' "$P"

sed -i.bak 's|^image_setup =.*|image_setup = ../../etc/hostname|' "$P"
expect fail "without '..'" 'image_setup may not point outside the project' make -s image-build DRY_RUN=1
sed -i.bak 's|^image_setup =.*|image_setup = image-setup.sh|' "$P"
expect 0 'docker build' 'image-build DRY_RUN prints the plan' make -s image-build DRY_RUN=1
expect 0 'built localhost' 'image-build builds the image' make -s image-build
IMG=$(sed -n 's/^built \(localhost[^ ]*\).*/\1/p' "$OUT")
[ -n "$IMG" ] || fail "could not read the image name"
expect 0 'up to date' 'image-build repeated rebuilds nothing' make -s image-build
expect 0 'example-project .* yes ' 'image-list shows it as built' make -s image-list
sed -i.bak 's|^toolchain_apt =.*|toolchain_apt = jq file|' "$P"
expect 0 'docker build' 'a changed profile names a different image' make -s image-build DRY_RUN=1
! grep -qF "$IMG" "$OUT" || fail "the tag did not change with the profile"
ok 'the tag is a hash of the inputs'
expect 0 'built localhost' 'the changed profile builds a second image' make -s image-build
IMG2=$(sed -n 's/^built \(localhost[^ ]*\).*/\1/p' "$OUT")
expect 0 "removed $IMG" 'image-prune removes the older image' make -s image-prune
docker image inspect "$IMG2" >/dev/null 2>&1 || fail "image-prune removed the current image"
ok 'image-prune keeps the current image'
IMG=$IMG2

mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/sf"
printf 'SECRET=from-the-secret-file\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/sf/app-env"
# The throwaway repository belongs to another user than the one in the image.
printf '[safe]\n\tdirectory = *\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/gitconfig"
chmod -R a+rX "$PRIMARY_FACILITATOR_LOCAL_DIR/sf" "$PRIMARY_FACILITATOR_LOCAL_DIR/gitconfig"
run() { # COMMAND [extra docker args…]
  local command=$1
  shift
  docker run --rm -v "$CO:/src:ro" -v "$PRIMARY_FACILITATOR_LOCAL_DIR/sf:/primary-facilitator/secret-files:ro" \
    -v "$PRIMARY_FACILITATOR_LOCAL_DIR/gitconfig:/home/runner/.gitconfig:ro" \
    -e PRIMARY_FACILITATOR_REPOSITORY=file:///src -e PRIMARY_FACILITATOR_REF="$REF" -e PRIMARY_FACILITATOR_STAGE=unit -e PRIMARY_FACILITATOR_COMMAND="$command" \
    -e PRIMARY_FACILITATOR_SECRET_FILES=app-env=app/.env -e PRIMARY_FACILITATOR_SIZE=small -e PRIMARY_FACILITATOR_CPUS=2 \
    -e PRIMARY_FACILITATOR_MEMORY_MB=4096 -e CODE_HOST_TOKEN=do-not-print "$@" "$IMG"
}
expect 0 'tool: from-setup' 'the stage runner fetches the commit and runs the stage with the project toolchain' run 'make hello'
grep -q 'size: small' "$OUT" || fail "the size was not handed to the stage"
grep -q 'SECRET=from-the-secret-file' "$OUT" || fail "the secret file was not placed"
! grep -q 'do-not-print' "$OUT" || fail "the token was printed"
ok 'the stage sees its size and its secret file, and the token is not printed'
expect 7 'finished with exit code 7' "the stage's exit code is the job's" run 'sh -c "exit 7"'
expect 90 'could not fetch' 'an unknown commit is a fetch failure, not a test failure' \
  run 'make hello' -e PRIMARY_FACILITATOR_REF=0000000000000000000000000000000000000000
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m second
REF=$(git -C "$CO" rev-parse HEAD)
expect 0 '^count=1$' 'by default a job fetches the commit alone' run 'echo count=$(git rev-list --count HEAD)'
expect 0 '^count=2$' 'PRIMARY_FACILITATOR_FETCH_DEPTH=0 fetches the history too' run 'echo count=$(git rev-list --count HEAD)' -e PRIMARY_FACILITATOR_FETCH_DEPTH=0
expect 91 'must be a number' 'a fetch depth that is not a number is bad input' run 'true' -e PRIMARY_FACILITATOR_FETCH_DEPTH=all
git -C "$CO" branch release/next HEAD~1
expect 0 "^trunk=1 next=1 head=$REF\$" 'fetch_refs brings other branches into the job as origin/<branch>, and the job still tests its own commit' \
  run 'echo trunk=$(git rev-list --count origin/main) next=$(git rev-list --count origin/release/next) head=$(git rev-parse HEAD)' -e 'PRIMARY_FACILITATOR_FETCH_REFS=main release/next'
expect 90 'could not fetch branch nope' 'a branch that does not exist is a fetch failure' run 'true' -e PRIMARY_FACILITATOR_FETCH_REFS=nope
expect 91 'not a branch name' 'a branch name with odd characters is bad input' run 'true' -e 'PRIMARY_FACILITATOR_FETCH_REFS=main;id'
expect 0 'primary-facilitator job <job@primary-facilitator.invalid>' 'a job has a neutral git identity' run 'git var GIT_AUTHOR_IDENT'
expect 0 'fixture@example.invalid' "the job's identity gives way to one a command sets for itself" run 'git -c user.email=fixture@example.invalid var GIT_AUTHOR_IDENT'
git -C "$CO" branch release/older HEAD~1
expect 0 'fetched origin/release/\*: 2 branches' 'a pattern in fetch_refs brings every matching branch' \
  run 'git for-each-ref --format="%(refname:short)" refs/remotes/origin | sort | tr "\n" " "' -e 'PRIMARY_FACILITATOR_FETCH_REFS=release/*'
grep -q 'origin/release/next origin/release/older' "$OUT" || fail "the pattern did not fetch both branches"
ok 'both branches under the pattern are in the job'
git -C "$CO" worktree add -q "$PRIMARY_FACILITATOR_LOCAL_DIR/wt" -b work/in-worktree
git -C "$PRIMARY_FACILITATOR_LOCAL_DIR/wt" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m 'only in a linked worktree'
WREF=$(git -C "$PRIMARY_FACILITATOR_LOCAL_DIR/wt" rev-parse HEAD)
chmod -R a+rX "$CO"
expect 0 'only in a linked worktree' "a job fetches a commit that exists only in a linked worktree, from the main checkout's repository" \
  run 'git log -1 --format=%s' -e PRIMARY_FACILITATOR_REF="$WREF"
W=$PRIMARY_FACILITATOR_LOCAL_DIR/work && mkdir -p "$W" && chmod 777 "$W"
expect 7 'finished with exit code 7' 'a failing stage ends as before' run 'sh -c "exit 7"' -v "$W:/work"
[ -z "$(ls -A "$W")" ] || fail "the clone and its secret file outlived the stage: $(ls -A "$W")"
ok 'the clone, with the secret file placed in it, is gone when the stage ends, also after a failure'
# A stage whose containers left files the runner may not remove (here: a directory it cannot
# write) still ends with its own code; the cleanup says what it left and changes nothing else.
expect 0 'left in /work/checkout what a container wrote there as another user' 'a passed stage stays passed when its checkout cannot be removed entirely' \
  run 'mkdir -p kept && touch kept/f && chmod 0555 kept' -v "$W:/work"
grep -q 'finished with exit code 0' "$OUT" || fail "the stage's own code was not 0"
docker run --rm --user 0 --entrypoint sh -v "$W:/work" "$IMG" -c "rm -rf /work/checkout" >/dev/null 2>&1 || true  # as the files were left: by another user
expect 7 'finished with exit code 7' 'and a failed stage keeps its own code' \
  run 'mkdir -p kept && touch kept/f && chmod 0555 kept; exit 7' -v "$W:/work"
docker run --rm --user 0 --entrypoint sh -v "$W:/work" "$IMG" -c "rm -rf /work/checkout" >/dev/null 2>&1 || true  # as the files were left: by another user
expect 0 'Compose' 'the image carries the Docker client with compose' \
  docker run --rm --entrypoint docker "$IMG" compose version
printf 'all %d checks passed\n' "$n"
