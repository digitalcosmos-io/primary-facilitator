#!/usr/bin/env bash
# Test of the pipeline-* commands: the division dialog, the saved division, the Terraform plan
# and the overlay, against made-up nodes of unequal size; then a whole run, the claim on a
# pipeline and the queue of a project, against a cluster that is a script. No cluster is contacted.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
L=$PRIMARY_FACILITATOR_LOCAL_DIR
P=$L/projects/example-project.conf
C=$L/pipelines/pipeline-1.conf
CO=$L/checkout

mkdir -p "$L/projects" "$CO/deploy/test-stack"
git -C "$CO" init -q -b main
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
sed "s|^checkout = .*|checkout = $CO|; s|^repository = .*|repository = https://example.invalid/example-org/example-project.git|" config/project.example.conf >"$P"
printf 'lab-host-a 4000 8000 4000 8000\nlab-host-b 8000 16000 8000 16000\nlab-host-c 2000 4000 2000 4000\n' >"$L/nodes"
export PRIMARY_FACILITATOR_NODES_FILE=$L/nodes

expect fail 'name the pipeline' 'pipeline-plan needs a name' make -s pipeline-plan ACCEPT=1
expect fail 'declares no service' 'a profile without services cannot be divided' make -s pipeline-plan NAME=pipeline-1 ACCEPT=1
cat >>"$P" <<'CONF'
pipeline_stack = deploy/test-stack
service.database.cpus = 2
service.database.memory = 4Gi
service.api.cpus = 2
service.api.memory = 2Gi
service.cache.cpus = 500m
service.cache.memory = 512Mi
service.cache.with = api
service.web.cpus = 1
service.web.memory = 6Gi
CONF
expect 0 'read-only until accepted' 'pipeline-plan DRY_RUN prints the plan' make -s pipeline-plan NAME=pipeline-1 DRY_RUN=1
[ ! -e "$C" ] || fail "DRY_RUN saved a division"
ok 'pipeline-plan DRY_RUN changes nothing'

run_dialog() { printf "$1" | make -s pipeline-plan NAME=pipeline-1 >"$OUT" 2>&1; }
run_dialog 'q\n' && fail "quitting the dialog should not succeed"
[ ! -e "$C" ] || fail "quitting saved a division"
ok 'quitting the dialog saves nothing'
run_dialog 'm web lab-host-c\na\n' || fail "the dialog failed: $(cat "$OUT")"
grep -q 'refused: web needs 1 CPU and 6144 Mi; lab-host-c has' "$OUT" || fail "a move that does not fit was not refused"
ok 'a move onto a node that is too small is refused, with the numbers'
[ "$(grep -c '^place ' "$C")" = 4 ] || fail "not every service was placed"
ok 'accepting saves a node for every service'
[ "$(awk '$2 == "api" { print $3 }' "$C")" = "$(awk '$2 == "cache" { print $3 }' "$C")" ] || fail "services that must share a node were separated"
ok 'services declared to share a node stay together'
while read -r node _cpu mem _; do
  used=$(awk -v n="$node" '$1 == "place" && $3 == n { print $2 }' "$C" | while read -r s; do
    case $s in database) echo 4096 ;; api) echo 2048 ;; cache) echo 512 ;; web) echo 6144 ;; esac; done | awk '{ t += $1 } END { print t + 0 }')
  [ "$used" -le "$mem" ] || fail "$node holds $used Mi of services but has $mem"
done <"$L/nodes"
ok 'no node is given more memory than it has'

run_dialog 'm api lab-host-b\nm database lab-host-a\na\n' || fail "the dialog failed: $(cat "$OUT")"
[ "$(awk '$2 == "api" { print $3 }' "$C")$(awk '$2 == "cache" { print $3 }' "$C")" = lab-host-blab-host-b ] || fail "moving a service did not take its partner along"
ok 'moving a service takes the one it shares a node with along'
expect 0 'saved' 'pipeline-plan ACCEPT=1 keeps an earlier division' make -s pipeline-plan NAME=pipeline-1 ACCEPT=1
[ "$(awk '$2 == "api" { print $3 }' "$C")" = lab-host-b ] || fail "re-planning threw away what the operator had moved"
ok 'what the operator moved survives planning again'

expect 0 'pipeline-1 .*example-project .* 3 .* 4 .*no' 'pipeline-list shows the pipeline, not yet applied' make -s pipeline-list
expect 0 'terraform -chdir=.*terraform/pipeline apply' 'pipeline-apply DRY_RUN plans Terraform and names the namespace' make -s pipeline-apply NAME=pipeline-1 DRY_RUN=1
grep -q 'namespace primary-facilitator-example-project-pipeline-1' "$OUT" || fail "the namespace was not named"
[ ! -e "$L/pipelines/pipeline-1.tfvars.json" ] || fail "DRY_RUN wrote the variables"
ok 'pipeline-apply DRY_RUN changes nothing'

expect fail 'every node belongs to another pipeline' 'a second pipeline finds every node taken' make -s pipeline-plan NAME=pipeline-2 ACCEPT=1
printf 'lab-host-d 8000 16000 8000 16000\n' >>"$L/nodes"
expect 0 'saved' 'a new machine makes room for a second pipeline' make -s pipeline-plan NAME=pipeline-2 ACCEPT=1
[ "$(grep -c '^node ' "$L/pipelines/pipeline-2.conf")" = 1 ] || fail "the second pipeline took a node of the first"
ok 'a node carries one pipeline'

expect fail 'no kustomization.yaml' 'pipeline-render needs the stack the project ships' make -s pipeline-render NAME=pipeline-1
printf 'apiVersion: kustomize.config.k8s.io/v1beta1\nkind: Kustomization\nresources: []\n' >"$CO/deploy/test-stack/kustomization.yaml"
expect 0 'overlay' 'pipeline-render writes the overlay' make -s pipeline-render NAME=pipeline-1
K=$L/pipelines/pipeline-1/overlay/kustomization.yaml
grep -q 'name: database}' "$K" && grep -q 'kubernetes.io/hostname: lab-host-a' "$K" || fail "the overlay does not pin a service to its node"
ok 'the overlay pins each service to its node'
grep -q 'requests: {cpu: 2000m, memory: 4096Mi}, limits: {memory: 4096Mi}' "$K" || fail "the overlay does not carry the sizes the plan counted with"
ok 'the overlay gives each service the size the plan counted with'
if command -v kubectl >/dev/null 2>&1; then
  printf 'resources: [database.yaml]\n' >>"$CO/deploy/test-stack/kustomization.yaml"
  sed -i.bak 's/^resources: \[\]$//' "$CO/deploy/test-stack/kustomization.yaml"
  printf 'apiVersion: apps/v1\nkind: StatefulSet\nmetadata: {name: database}\nspec:\n  selector: {matchLabels: {app: database}}\n  template:\n    metadata: {labels: {app: database}}\n    spec:\n      containers:\n        - {name: database, image: example/database:1}\n' >"$CO/deploy/test-stack/database.yaml"
  kubectl kustomize "$L/pipelines/pipeline-1/overlay" >"$OUT" 2>/dev/null || fail "kustomize cannot build the overlay"
  grep -q 'kubernetes.io/hostname: lab-host-a' "$OUT" && grep -q 'memory: 4096Mi' "$OUT" && grep -q 'namespace: primary-facilitator-example-project-pipeline-1' "$OUT" ||
    fail "the built stack is not pinned, sized and in the pipeline's namespace"
  ok 'kustomize builds the overlay: the workload is pinned, sized and in the namespace of the pipeline'
fi

# one commit through the pipeline
expect fail 'names no pipeline_stages' 'pipeline-run needs the stages that test against the stack' make -s pipeline-run NAME=pipeline-1 DRY_RUN=1
printf 'pipeline_stages = integration\nstage.integration.shards = 3\npipeline_build = make images\npipeline_image.api = example/api\n' >>"$P"
mkdir -p "$L/state/images"
echo 'primary-facilitator/example-project-runner:abc123' >"$L/state/images/example-project"
expect fail 'not a commit' 'pipeline-run refuses a ref that is not a commit' make -s pipeline-run NAME=pipeline-1 DRY_RUN=1 REF=nonsense
expect 0 'one commit at a time' 'pipeline-run DRY_RUN prints the whole plan' make -s pipeline-run NAME=pipeline-1 DRY_RUN=1
grep -q 'in a clean checkout of .*: make images' "$OUT" || fail "the project's image build is not planned"
ok "the project's own command builds the images, from a clean checkout of the commit"
[ "$(grep -c 'stage integration of .*, shard [123] of 3' "$OUT")" = 3 ] || fail "a stage with three shards did not become three jobs"
ok 'a stage cut into shards becomes that many jobs side by side'
grep -q 'PRIMARY_FACILITATOR_PIPELINE_NAMESPACE, value: "primary-facilitator-example-project-pipeline-1"' "$OUT" || fail "a test job is not told where the stack is"
grep -q 'PRIMARY_FACILITATOR_SHARD, value: "2"' "$OUT" && grep -q 'PRIMARY_FACILITATOR_SHARDS, value: "3"' "$OUT" || fail "a job is not told which shard it is"
ok 'each test job is told where the stack is and which shard it is'
grep -q 'priority land' "$OUT" || fail "a pipeline run is not given the landing priority"
ok 'a pipeline run goes ahead of other work'
expect fail 'planned but not applied' 'pipeline-run refuses a pipeline Terraform has not created' make -s pipeline-run NAME=pipeline-1
[ ! -e "$L/pipelines/pipeline-1.claim" ] || fail "a refused run left the pipeline taken"
ok 'a refused run does not leave the pipeline taken'
if command -v kubectl >/dev/null 2>&1; then
  make -s pipeline-render NAME=pipeline-1 REF=HEAD >/dev/null
  sed -i.bak 's|image: example/database:1|image: example/api:dev|' "$CO/deploy/test-stack/database.yaml"
  kubectl kustomize "$L/pipelines/pipeline-1/overlay" >"$OUT" 2>/dev/null || fail "kustomize cannot build the overlay of a commit"
  T=$(git -C "$CO" rev-parse HEAD | cut -c1-12)
  grep -q "image: registry.primary-facilitator.internal/primary-facilitator/example-project/api:$T" "$OUT" || fail "the commit's image is not taken from the cluster registry"
  grep -q "primary-facilitator/run: pipeline-1-$T" "$OUT" || fail "the stack is not labelled with its run"
  ok "the overlay of a commit takes its images from the cluster registry at the commit's tag, labelled with the run"
fi

# A run for real, against a cluster that is a script: who holds the pipeline, a run that belongs
# to the primary, its record, cancelling, a kept stack, a run that is gone.
mkdir -p "$L/fake-bin"
cat >"$L/fake-bin/kubectl" <<F
#!/bin/sh
echo "\$*" >>"$L/kubectl.calls"
case "\$*" in
  *"apply -f -"*) cat >>"$L/applied" ;;
  *"create secret generic"*) printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: made-by-the-test\n' ;;
  *"rollout status"*) [ ! -f "$L/hang" ] || sleep 300 ;;
  *"items[0].metadata.name"* | *"items[-1:].metadata.name"*) echo pod-1 ;;
  *exitCode*) cat "$L/stage-exit" ;;
  *".status.phase"*) echo Succeeded ;;
  *"spec.nodeName"*) echo lab-host-a ;;
  *" logs "*) echo "output of the stage" ;;
  *"get all,persistentvolumeclaims"*) cat "$L/leftover" 2>/dev/null ;;
  *"get nodes -l primary-facilitator/pipeline."*) cat "$L/pipeline-nodes" ;;
esac
exit 0
F
chmod +x "$L/fake-bin/kubectl"
on_cluster() { PATH=$L/fake-bin:$PATH "$@"; }
pipeline() { NAME=pipeline-1 scripts/pipeline.sh "$@"; }
git -C "$CO" add -A
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q -m stack
T=$(git -C "$CO" rev-parse HEAD | cut -c1-12)
sed -i.bak 's/^pipeline_build = .*/pipeline_build = echo images built/' "$P"
echo applied >"$L/pipelines/pipeline-1.tfstate"
echo cluster >"$L/state/kubeconfig"
echo 0 >"$L/stage-exit"
CLAIM=$L/pipelines/pipeline-1.claim
# What the cluster says of the nodes that carry a pipeline's mark: name, held back or not, ready.
awk '$1 == "node" { print $2 "  True" }' "$L/pipelines/pipeline-1.conf" "$L/pipelines/pipeline-2.conf" >"$L/pipeline-nodes"
N1=$(awk '$1 == "node" { print $2; exit }' "$C")
free_within() { local i=0; while [ -d "$CLAIM" ] && [ "$i" -lt "$1" ]; do sleep 0.2; i=$((i + 1)); done; [ ! -d "$CLAIM" ]; }

printf 'pipeline_run_minutes = soon\n' >>"$P"
expect fail 'must be a number of minutes' 'a time limit that is not a number is refused' make -s pipeline-run NAME=pipeline-1 DRY_RUN=1
sed -i.bak '/^pipeline_run_minutes/d' "$P"
expect 0 "passed (exit 0)" 'a run goes from build to verdict and is followed to its end' on_cluster make -s pipeline-run NAME=pipeline-1
grep -q 'images built' "$OUT" && grep -q 'database ready on' "$OUT" && grep -q 'output of the stage' "$OUT" || fail "the run's log does not show its steps"
ok "the log shows the build, the stack and the stages' output"
[ ! -d "$CLAIM" ] || fail "a finished run left the pipeline taken"
ok 'a finished run gives the pipeline back'
grep -q "pipeline-run: \"pipeline-1-$T\"" "$L/applied" || fail "the test jobs do not carry the run they belong to"
ok 'the test jobs of a run are marked with it'
grep -q 'primary-facilitator/pipeline.pipeline-1: "example-project"' "$L/applied" || fail "a test job of the run may land on a node outside its pipeline"
grep -q '{key: primary-facilitator/pipeline, operator: Equal, value: "pipeline-1", effect: NoSchedule}' "$L/applied" || fail "a test job of the run is not let onto its pipeline's nodes"
ok "the test jobs of a run stay on the nodes of its pipeline"
grep -q "taint nodes $N1 primary-facilitator/pipeline=pipeline-1:NoSchedule --overwrite" "$L/kubectl.calls" || fail "the nodes were not closed to other work for the run"
grep -q "taint nodes $N1 primary-facilitator/pipeline:NoSchedule-" "$L/kubectl.calls" || fail "the nodes were not opened again after the run"
ok "a pipeline's nodes are closed to other work for the run and opened after it"
grep -q 'tolerations, value: \[{key: primary-facilitator/pipeline, operator: Equal, value: pipeline-1' "$L/pipelines/pipeline-1/overlay/kustomization.yaml" || fail "the stack is not let onto its own nodes"
ok "the stack's services are let onto the closed nodes"

# Secrets of the stack: named in the profile, files on the primary, in the pipeline's namespace
# for the length of the run, and never in what is printed.
grep -q 'create secret generic' "$L/kubectl.calls" && fail "a run without secrets for the stack created one"
ok 'a stack that names no secret gets none'
mkdir -p "$L/secrets/example-project"
printf 'DATABASE_PASSWORD=not-a-real-password\n' >"$L/secrets/example-project/pipeline.env"
printf 'not-a-real-key\n' >"$L/secrets/example-project/service-account.json"
printf 'pipeline_secret_file.service-account.source = service-account.json\npipeline_secret_file.missing.source = absent.pem\n' >>"$P"
expect fail 'secret file of the stack missing: .*absent.pem' 'a secret file the profile names and that is not there stops the plan' make -s pipeline-run NAME=pipeline-1 DRY_RUN=1
expect fail 'nothing was started' 'and stops a run before it takes the pipeline' on_cluster make -s pipeline-run NAME=pipeline-1
[ ! -d "$CLAIM" ] || fail "a run refused for a missing secret took the pipeline"
sed -i.bak 's|^pipeline_secret_file.missing.source = .*|pipeline_secret_file.missing.source = ../outside|' "$P"
expect fail 'must name a file under' 'a secret source outside the secrets directory is refused' make -s pipeline-run NAME=pipeline-1 DRY_RUN=1
sed -i.bak '/^pipeline_secret_file.missing/d' "$P"
expect 0 'secrets in primary-facilitator-example-project-pipeline-1, removed with the stack: primary-facilitator-env (pipeline.env), primary-facilitator-files (service-account)' 'the plan names the secrets of the stack' make -s pipeline-run NAME=pipeline-1 DRY_RUN=1
grep -q 'not-a-real' "$OUT" && fail "the plan printed the contents of a secret"
ok 'the plan prints names, never contents'
: >"$L/kubectl.calls"; : >"$L/applied"
expect 0 "passed (exit 0)" 'a run with secrets for the stack passes' on_cluster make -s pipeline-run NAME=pipeline-1
grep -q 'secrets for the stack: primary-facilitator-env (pipeline.env), primary-facilitator-files (service-account)' "$OUT" || fail "the run's log does not name the secrets it gave the stack"
grep -q 'not-a-real' "$OUT" "$L/kubectl.calls" && fail "the contents of a secret reached the log or a command line"
ok "the run's log names them and nothing shows their contents"
grep -q -- "-n primary-facilitator-example-project-pipeline-1 create secret generic primary-facilitator-env --from-env-file=$L/secrets/example-project/pipeline.env" "$L/kubectl.calls" || fail "the environment secret was not created in the pipeline's namespace"
grep -q -- "create secret generic primary-facilitator-files --from-file=service-account=$L/secrets/example-project/service-account.json" "$L/kubectl.calls" || fail "the file secret was not created under the id's key"
ok "both secrets are created in the pipeline's namespace from the files on the primary"
grep -q "primary-facilitator/run: \"pipeline-1-$T\"" "$L/applied" || fail "the secrets do not carry the run's label"
[ "$(grep -n 'create secret generic' "$L/kubectl.calls" | head -n 1 | cut -d: -f1)" -lt "$(grep -n 'apply -k' "$L/kubectl.calls" | head -n 1 | cut -d: -f1)" ] || fail "the stack was applied before its secrets"
grep -q 'delete all,configmaps,secrets,.* -l primary-facilitator/run' "$L/kubectl.calls" || fail "the secrets are not removed with the stack"
ok 'they are there before the stack, carry its run and go with it'
expect fail 'ok    stack-secret:service-account' 'project-check lists the secrets of the stack (the example profile fails on other rows)' make -s project-check PROJECT=example-project
rm -rf "$L/secrets/example-project"; sed -i.bak '/^pipeline_secret_file/d' "$P"
expect 0 "$T .*primary .*passed" 'pipeline-status lists the run with who asked and its verdict' on_cluster make -s pipeline-status NAME=pipeline-1
grep -q '^pipeline-1 .* free ' "$OUT" || fail "pipeline-status does not say the pipeline is free"
ok 'pipeline-status says the pipeline is free'
expect 0 'images built' 'pipeline-logs prints the log of the newest run' make -s pipeline-logs NAME=pipeline-1
expect 0 'passed (exit 0)' 'pipeline-wait on a run that has ended gives its log and its code' make -s pipeline-wait NAME=pipeline-1
sed -i.bak "s/^$N1  True/$N1 true True/" "$L/pipeline-nodes"
expect 96 'is not ready or is held back from work' 'a run does not start when a node of the division is held back' on_cluster pipeline run
grep -q 'not-prepared (exit 96)' "$OUT" || fail "a node that is not there was taken for a test failure"
sed -i.bak "/^$N1 /d" "$L/pipeline-nodes"
expect 96 'does not carry the mark of pipeline-1' 'nor when a node has lost its mark or left the cluster' on_cluster pipeline run
awk '$1 == "node" { print $2 "  True" }' "$L/pipelines/pipeline-1.conf" "$L/pipelines/pipeline-2.conf" >"$L/pipeline-nodes"
[ ! -d "$CLAIM" ] || fail "a run that could not start left the pipeline taken"
ok 'a run that could not start gives the pipeline back'
echo 3 >"$L/stage-exit"
expect 3 'failed (exit 3)' "a failing stage is the run's exit code" on_cluster pipeline run
expect 3 'failed (exit 3)' 'pipeline-wait repeats the code of a failed run' pipeline wait
echo 0 >"$L/stage-exit"
echo 'deployment.apps/database' >"$L/leftover"
expect 0 'removing what an earlier run left' 'a run first removes what an earlier one left in the namespace' on_cluster make -s pipeline-run NAME=pipeline-1
rm -f "$L/leftover"

# Two requests in the same moment: one gets the pipeline. The stack never becomes ready here, so
# the run that got it stays at that step.
touch "$L/hang"
(on_cluster make -s pipeline-run NAME=pipeline-1 WAIT=0 >"$L/first" 2>&1 || true) &
(on_cluster make -s pipeline-run NAME=pipeline-1 WAIT=0 >"$L/second" 2>&1 || true) &
wait
[ "$(cat "$L/first" "$L/second" | grep -c 'is testing commit')" = 1 ] || fail "two requests at once did not end with exactly one run: $(cat "$L/first" "$L/second")"
ok 'of two requests in the same moment exactly one gets the pipeline'
grep -q 'is taken\|taken this moment' "$L/first" "$L/second" || fail "the request that lost was not told who holds the pipeline"
ok 'the other is told the pipeline is taken'
i=0; until [ "$(awk -F' = ' '$1 == "step" { print $2 }' "$CLAIM/info" 2>/dev/null)" = stack ] || [ "$i" -ge 100 ]; do sleep 0.2; i=$((i + 1)); done
expect 0 "pipeline-1 .* running .*$T .*primary .* stack" 'pipeline-status shows who holds it, for which commit and at which step' make -s pipeline-status
expect 0 ' running ' 'pipeline-list says the pipeline is taken' make -s pipeline-list
make -s project-capacity >"$OUT" 2>&1 || fail "project-capacity failed"
[ "$(awk -v n="$N1" '$1 == n { print $4, $5 }' "$OUT")" = "0.0 0.0Gi" ] || fail "an ordinary run is offered a node of a pipeline that is in use"
ok 'while a pipeline is in use its nodes offer nothing to other runs'
expect fail "is taken: commit $T, asked for by primary" 'a run is refused while another holds the pipeline, with who and since when' on_cluster make -s pipeline-run NAME=pipeline-1
expect fail 'a run is working on pipeline-1' 'pipeline-release refuses while a run is working' on_cluster make -s pipeline-release NAME=pipeline-1
expect fail 'a run is working on pipeline-1' 'pipeline-remove refuses while a run is working' make -s pipeline-remove NAME=pipeline-1 CONFIRM=yes
kill -0 "$(awk -F' = ' '$1 == "pid" { print $2 }' "$CLAIM/info")" || fail "the run did not outlive the command that started it"
ok 'the run goes on after the command that asked for it has ended'
expect 0 'pipeline-1 is free' 'pipeline-cancel stops the run and gives the pipeline back' on_cluster make -s pipeline-cancel NAME=pipeline-1
grep -q "delete jobs -l primary-facilitator/pipeline-run=pipeline-1-$T" "$L/kubectl.calls" || fail "a cancelled run left its test jobs"
ok "a cancelled run's test jobs are removed"
expect 130 'cancelled (exit 130)' 'a cancelled run is recorded as cancelled, not as a failure' pipeline wait
expect fail 'is free; nothing to cancel' 'pipeline-cancel on a free pipeline says so' make -s pipeline-cancel NAME=pipeline-1
rm -f "$L/hang"

# A kept stack keeps the pipeline; a run that is gone is taken over.
expect 0 'stays taken' 'KEEP=1 leaves the stack up and the pipeline taken' on_cluster make -s pipeline-run NAME=pipeline-1 KEEP=1
expect 0 ' kept ' 'pipeline-status shows the kept stack' make -s pipeline-status
expect fail 'holds a stack that was kept' 'a run is refused while a kept stack holds the pipeline' on_cluster make -s pipeline-run NAME=pipeline-1
expect fail 'no run is working' 'pipeline-cancel points a kept stack to pipeline-release' make -s pipeline-cancel NAME=pipeline-1
: >"$L/kubectl.calls"
expect 0 'pipeline-1 is free' 'pipeline-release removes the kept stack and gives the pipeline back' on_cluster make -s pipeline-release NAME=pipeline-1
grep -q "taint nodes $N1 primary-facilitator/pipeline:NoSchedule-" "$L/kubectl.calls" || fail "pipeline-release left the nodes closed"
ok 'pipeline-release opens the nodes again'
mkdir "$CLAIM"
printf 'commit = 0000000000000000000000000000000000000001\ntag = 000000000001\nclient = lab-client\nsince = 1\nstep = stack\nrecord = gone\npid = 999999\n' >"$CLAIM/info"
expect 0 ' abandoned .*lab-client' 'a pipeline held by a run that is gone is shown as abandoned' make -s pipeline-status
expect 0 'left taken by a run that is gone' 'the next run takes an abandoned pipeline over' on_cluster make -s pipeline-run NAME=pipeline-1
free_within 50 || fail "the pipeline was not given back"

# The queue of a project: a request names a commit, not a pipeline; it waits its turn, takes the
# first free pipeline, and two requests for one commit are one run.
request() { PROJECT=example-project scripts/pipeline.sh request; }
Q=$L/pipelines/queue/example-project
waiting() { find "$Q" -name '*.request' -exec grep -l '^state = waiting' {} + 2>/dev/null | wc -l; }
until_waiting() { local i=0; until [ "$(waiting)" = "$1" ] || [ "$i" -ge 100 ]; do sleep 0.2; i=$((i + 1)); done; [ "$(waiting)" = "$1" ]; }
expect 0 'join the run or the request' 'pipeline-request DRY_RUN prints the plan' make -s pipeline-request DRY_RUN=1
[ ! -d "$Q" ] || fail "DRY_RUN queued a request"
ok 'pipeline-request DRY_RUN queues nothing'
expect 0 'passed (exit 0)' 'a request finds the free pipeline and is followed to its verdict' on_cluster request
grep -q 'pipeline-1 taken for commit' "$OUT" || fail "the request did not become a run on the pipeline"
ok 'a request becomes a run on the first free pipeline'
touch "$L/hang"
on_cluster make -s pipeline-request WAIT=0 >/dev/null
i=0; until [ -d "$CLAIM" ] || [ "$i" -ge 100 ]; do sleep 0.2; i=$((i + 1)); done
[ -d "$CLAIM" ] || fail "the first request did not take the pipeline"
expect 0 'joining that run' 'a request for the commit a pipeline is testing joins that run' on_cluster make -s pipeline-request WAIT=0
[ "$(waiting)" = 0 ] || fail "a request for a commit under test was queued again"
ok 'no second run is queued for a commit under test'
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m second
T2=$(git -C "$CO" rev-parse HEAD | cut -c1-12)
expect 0 "commit $T2 of example-project waits for a pipeline" 'a request for another commit waits while the pipeline is taken' on_cluster env PRIMARY_FACILITATOR_CLIENT=lab-client make -s pipeline-request WAIT=0
until_waiting 1 || fail "the request is not in the queue"
expect 0 'joining that request' 'a second request for a waiting commit joins it' on_cluster make -s pipeline-request WAIT=0
[ "$(waiting)" = 1 ] || fail "one commit is in the queue twice"
ok 'one commit is in the queue once, whoever asks'
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m third
T3=$(git -C "$CO" rev-parse HEAD | cut -c1-12)
on_cluster make -s pipeline-request WAIT=0 >/dev/null
until_waiting 2 || fail "the third commit is not in the queue"
expect 0 "$T2 .*lab-client" 'pipeline-status lists the requests that wait, with who asked' make -s pipeline-status
[ "$(grep -A3 '^WAITING' "$OUT" | grep -n "$T3" | cut -d: -f1)" = 3 ] || fail "the queue is not in the order of asking"
ok 'the queue is in the order of asking'
R3=$(basename "$(grep -l "tag = $T3" "$Q"/*.request)" .request)
expect 0 'out of the queue' 'pipeline-cancel REQUEST= takes a waiting request out' make -s pipeline-cancel REQUEST="$R3"
expect fail 'no request' 'cancelling a request that is not there says so' make -s pipeline-cancel REQUEST="$R3"
# A second pipeline of the project comes free: the request at the head takes it without waiting
# for the first.
echo applied >"$L/pipelines/pipeline-2.tfstate"
rm -f "$L/hang"
# Up to a minute: the request looks again every few seconds, and on a loaded machine twenty
# seconds were not always enough. Wait for the run itself: its claim is there a moment before.
i=0; until ls "$L/pipelines/pipeline-2/runs"/*"$T2"* >/dev/null 2>&1 || [ "$i" -ge 300 ]; do sleep 0.2; i=$((i + 1)); done
ls "$L/pipelines/pipeline-2/runs"/*"$T2"* >/dev/null 2>&1 || fail "the waiting request did not take the second pipeline when it came free"
ok 'a waiting request takes whichever pipeline of the project is free first'
i=0; until ls "$L/pipelines/pipeline-2/runs"/*.result >/dev/null 2>&1 || [ "$i" -ge 150 ]; do sleep 0.2; i=$((i + 1)); done
grep -q '^verdict = passed' "$L/pipelines/pipeline-2/runs"/*.result || fail "the queued commit did not get its verdict"
grep -q '^client = lab-client' "$L/pipelines/pipeline-2/runs"/*.result || fail "the run does not say who asked for it"
ok 'the queued commit gets its verdict, recorded with who asked'
expect 0 'pipeline-1 is free' 'the run that held the first pipeline is cancelled as before' on_cluster make -s pipeline-cancel NAME=pipeline-1
rm -f "$L/pipelines/pipeline-2.tfstate"
rm -rf "$L/pipelines/pipeline-2" "$L/pipelines/queue"

# The same through the command a project's workflow uses, from the project's directory.
CLI=$PWD/bin/primary-facilitator
cli() { (cd "$CO" && PATH=$L/fake-bin:$PATH "$CLI" "$@"); }
printf 'project = another-project\nnode lab-host-z\n' >"$L/pipelines/pipeline-9.conf"
echo applied >"$L/pipelines/pipeline-9.tfstate"
expect 0 'join the run or the request' 'primary-facilitator pipeline request --dry-run prints the plan and asks for nothing' cli pipeline request --dry-run
[ ! -d "$L/pipelines/queue" ] || fail "a dry run queued a request"
expect 0 '^pipeline-1 .* free ' "primary-facilitator pipeline status shows the project's pipelines" cli pipeline status
! grep -q 'another-project' "$OUT" || fail "a project is shown the pipelines of another"
ok 'a project is not shown the pipelines of another'
cli pipeline status --json >"$L/status.json" 2>/dev/null || fail "pipeline status --json failed"
python3 -c 'import json,sys; a=json.load(open(sys.argv[1])); p=a["pipelines"]; assert [x["pipeline"] for x in p]==["pipeline-1","pipeline-2"] and p[0]["state"]=="free" and p[0]["commit"] is None and a["waiting"]==[], a' "$L/status.json" ||
  fail "pipeline status --json does not list the project's free pipeline as data"
ok 'pipeline status --json gives the pipelines and the requests that wait as data'
[ "$(cli pipeline status --field pipelines 2>/dev/null | head -c1)" = '[' ] || fail "--field does not work on pipeline status"
ok 'pipeline status takes --field'
expect fail 'usage: primary-facilitator pipeline' 'an unknown pipeline action is refused' cli pipeline bogus
touch "$L/hang"
PRIMARY_FACILITATOR_CLIENT=lab-client on_cluster make -s pipeline-request WAIT=0 >/dev/null
i=0; until [ "$(awk -F' = ' '$1 == "step" { print $2 }' "$CLAIM/info" 2>/dev/null)" = stack ] || [ "$i" -ge 100 ]; do sleep 0.2; i=$((i + 1)); done
expect 0 ' running .*lab-client' 'the status says which client asked for the run' cli pipeline status
[ "$(cli pipeline status --json 2>/dev/null | python3 -c 'import json,sys; p=[x for x in json.load(sys.stdin)["pipelines"] if x["state"]!="free"][0]; print(p["state"], p["from"])')" = 'running lab-client' ] ||
  fail "pipeline status --json does not say the pipeline runs for the client"
ok 'pipeline status --json says who holds a pipeline'
expect fail 'was asked for by lab-client; only that machine' 'a client cannot stop what another client asked for' env PRIMARY_FACILITATOR_CLIENT=other-client sh -c "cd '$CO' && PATH='$L/fake-bin':\$PATH '$CLI' pipeline cancel"
[ -d "$CLAIM" ] || fail "the refused cancel stopped the run"
ok 'the run goes on after a cancel that was refused'
expect 0 'pipeline-1 is free' 'the client that asked can stop its run' env PRIMARY_FACILITATOR_CLIENT=lab-client sh -c "cd '$CO' && PATH='$L/fake-bin':\$PATH '$CLI' pipeline cancel"
rm -f "$L/hang"
expect 130 'cancelled (exit 130)' "primary-facilitator pipeline wait gives the log and the code of the commit's last run" cli pipeline wait
code=0; cli pipeline wait --json >"$L/wait.json" 2>"$L/wait.err" || code=$?
[ "$code" = 130 ] && grep -q 'cancelled (exit 130)' "$L/wait.err" &&
  python3 -c 'import json,sys; a=json.load(open(sys.argv[1])); assert a["verdict"]=="cancelled" and a["exit_code"]==130 and a["action"]=="wait" and len(a["commit"])==40, a' "$L/wait.json" ||
  fail "pipeline wait --json does not give one answer on stdout with the log on stderr"
ok 'pipeline wait --json: the log on stderr, one answer with the verdict on stdout, the same exit code'
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m never-run
expect fail 'no run and no request of commit' 'pipeline wait for a commit nobody asked about says so' cli pipeline wait
rm -f "$L/pipelines/pipeline-9.conf" "$L/pipelines/pipeline-9.tfstate" "$L/pipelines/pipeline-1.tfstate"
expect 94 'has no pipeline on this cluster' 'without a pipeline the command answers not usable, so a workflow falls back' cli pipeline request
echo applied >"$L/pipelines/pipeline-1.tfstate"
rm -rf "$L/pipelines/queue"
expect fail 'has no applied pipeline' 'a request for a project without an applied pipeline is refused' env PROJECT=example-project sh -c "rm -f '$L/pipelines/pipeline-1.tfstate'; scripts/pipeline.sh request"
rm -f "$L/pipelines/pipeline-1.tfstate" "$L/state/kubeconfig"
rm -rf "$L/pipelines/pipeline-1/runs"

# measured speed steers the proposal
mkdir -p "$L/state/nodes"
printf 'cpu_single=500\ndisk_sync_write_iops=90\n' >"$L/state/nodes/lab-host-b.benchmark"
printf 'cpu_single=1400\ndisk_sync_write_iops=900\n' >"$L/state/nodes/lab-host-a.benchmark"
printf 'service.database.prefers = disk\n' >>"$P"
rm -f "$C"
expect 0 'saved' 'pipeline-plan reads the benchmarks' make -s pipeline-plan NAME=pipeline-1 ACCEPT=1
[ "$(awk '$2 == "database" { print $3 }' "$C")" = lab-host-a ] || fail "a disk-hungry service was not proposed for the fastest disk that fits"
ok 'a service that prefers disk is proposed for the fastest measured disk that fits'
grep -q 'core 1400, disk 900' "$OUT" || fail "the table does not show what was measured"
ok 'the table shows what was measured on each node'
printf 'service.api.prefers = gpu\n' >>"$P"
expect fail 'must be cpu or disk' 'an unknown preference is refused' make -s pipeline-plan NAME=pipeline-1 ACCEPT=1
sed -i.bak '/service.api.prefers/d' "$P"

expect 0 'rm -rf' 'pipeline-remove DRY_RUN prints the plan' make -s pipeline-remove NAME=pipeline-2 DRY_RUN=1
expect 0 'removed pipeline-2' 'pipeline-remove removes a pipeline that was never applied' make -s pipeline-remove NAME=pipeline-2 CONFIRM=yes
[ ! -e "$L/pipelines/pipeline-2.conf" ] || fail "the division is still there"
ok 'a removed pipeline frees its nodes'
if command -v terraform >/dev/null 2>&1; then
  terraform -chdir=terraform/pipeline fmt -check >/dev/null || fail "terraform/pipeline is not formatted (terraform fmt)"
  ok 'the Terraform module is formatted'
fi
printf 'all %d checks passed\n' "$n"
