#!/usr/bin/env bash
# Test of what test-run would submit: stage order, size choice, the job manifest. No cluster.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
CO=$PRIMARY_FACILITATOR_LOCAL_DIR/checkout
NODES=$PRIMARY_FACILITATOR_LOCAL_DIR/nodes
export PRIMARY_FACILITATOR_NODES_FILE=$NODES

mkdir -p "$CO"
git -C "$CO" init -q -b main
git -C "$CO" remote add origin https://example.invalid/example-org/example-project.git
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
make -s project-add NAME=example-project CHECKOUT="$CO" >/dev/null
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 3500 6000 3500 6000\n' >"$NODES"

expect fail 'no runner image' 'test-run refuses without a runner image' make -s test-run DRY_RUN=1
mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/state/images"
echo 'primary-facilitator/example-project-runner:abc123' >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/images/example-project"
expect fail 'not a commit' 'test-run refuses a ref that is not a commit' make -s test-run DRY_RUN=1 REF=nonsense
printf 'stage.lint.command = make lint\nstage.lint.cpus = 1\nstage.lint.memory = 1Gi\n' >>"$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect 0 'stage unit of' 'test-run DRY_RUN prints every stage' make -s test-run DRY_RUN=1
grep -q 'wave 1 of 2, run unit-' "$OUT" && grep -q 'wave 1 of 2, run lint-' "$OUT" && grep -q 'wave 2 of 2, run integration-' "$OUT" ||
  fail "independent stages are not in one wave, or a stage is not after what it needs"
ok 'stages that do not need each other share a wave; a stage comes after what it needs'
[ "$(grep -n 'run unit-' "$OUT" | cut -d: -f1)" -lt "$(grep -n 'run integration-' "$OUT" | cut -d: -f1)" ] || fail "a stage ran before the stage it needs"
ok 'stages are ordered by their needs'
grep -q 'stage integration .* size large = 6 CPU / 10Gi' "$OUT" || fail "the largest size that fits was not chosen"
ok 'the largest size that fits a free node is chosen'
# A size no node offers even when idle is refused before anything is submitted; one that fits an
# idle node but none now is still accepted, and waits in the queue.
printf 'lab-host-a 4000 8000 4000 8000\nlab-host-b 3500 6000 3500 6000\n' >"$NODES"
expect fail 'fits no node this run may use, even an idle one: lab-host-a 4 CPU / 7.8Gi' 'test-run refuses a size larger than every node' make -s test-run DRY_RUN=1 STAGE=integration SIZE=large
printf 'lab-host-a 7000 13000 0 0\nlab-host-b 3500 6000 0 0\n' >"$NODES"
expect 0 'size large = 6 CPU / 10Gi' 'test-run accepts a size that fits a busy node, to wait for it' make -s test-run DRY_RUN=1 STAGE=integration SIZE=large
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 3500 6000 3500 6000\n' >"$NODES"
grep -q 'image: registry.primary-facilitator.internal/primary-facilitator/example-project-runner:abc123' "$OUT" || fail "wrong image"
grep -q 'name: PRIMARY_FACILITATOR_SIZE, value: "large"' "$OUT" || fail "the size is not handed to the job"
grep -q 'priorityClassName: primary-facilitator-new' "$OUT" || fail "wrong default priority"
ok 'the job names the image, the size and the default priority'
grep -q 'backoffLimit: 1' "$OUT" && grep -q 'type: DisruptionTarget' <<<"$(grep -A2 -- '- action: Count' "$OUT")" &&
  grep -q 'operator: NotIn, values: \[0\]' <<<"$(grep -A1 -- '- action: FailJob' "$OUT")" || fail "a run lost with its node is not started once more, or an exit code is retried"
ok 'a run lost with its node is started once more; an exit code ends the job at once'
[ "$(grep -c 'privileged: true' "$OUT")" = 1 ] || fail "exactly the stage with inner_docker must get a Docker daemon"
# The daemon's share of the size (6 CPUs / 10Gi less the runner's fifth), told to that job only.
grep -q 'name: PRIMARY_FACILITATOR_DOCKER_CPUS, value: "4.8"' "$OUT" && grep -q 'name: PRIMARY_FACILITATOR_DOCKER_MEMORY_MB, value: "8192"' "$OUT" || fail "the job is not told what its Docker daemon has"
[ "$(grep -c 'PRIMARY_FACILITATOR_DOCKER_CPUS' "$OUT")" = 1 ] || fail "a stage without its own Docker daemon is told a share of one"
ok 'only the stage that asks for it gets a private Docker daemon'
# A secret file named for one stage reaches that stage's job only, and only it is mounted there.
P=$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf
printf 'secret_file.model.source = model.onnx\nsecret_file.model.target = models/model.onnx\nsecret_file.model.stages = lint\n' >>"$P"
make -s test-run DRY_RUN=1 STAGES="lint unit" >"$OUT" 2>&1 || true
job_of() { awk -v s="$1" '/run [a-z]+-[0-9a-f]+-/ { on = ($0 ~ "run " s "-") } on' "$OUT"; }
LINT_JOB=$(job_of lint) UNIT_JOB=$(job_of unit)
grep -q 'model=models/model.onnx' <<<"$LINT_JOB" && grep -q -- '- {key: model, path: model}' <<<"$LINT_JOB" ||
  fail "the stage named by secret_file.model.stages does not get the file"
! grep -q 'model' <<<"$UNIT_JOB" || fail "a stage not named by secret_file.model.stages gets the file"
ok 'a secret file with .stages reaches the stages it names and no other'
sed -i.bak '/^secret_file.model/d' "$P"
# Caches kept on the node for a stage that names them, in the runner and in its Docker daemon.
printf 'stage.integration.cache = /home/runner/.npm /home/runner/.cache/pip\n' >>"$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
make -s test-run DRY_RUN=1 STAGE=integration >"$OUT" 2>&1 || fail "a stage with caches could not be planned"
grep -q 'hostPath: {path: /var/lib/primary-facilitator/cache/example-project/integration/1, type: DirectoryOrCreate}' "$OUT" && grep -q 'cache/example-project/integration/2' "$OUT" || fail "the caches are not host directories per project, stage and path"
[ "$(grep -c 'name: cache-1, mountPath: /home/runner/.npm' "$OUT")" = 2 ] || fail "the first cache is not in both the runner and the Docker daemon"
grep -q 'name: cache-owner' "$OUT" && grep -q 'chown -R 10001:10001 /cache/1 /cache/2' "$OUT" || fail "the cache directories are not given to the runner's user"
ok 'a stage keeps its caches on the node, in the runner and in its Docker daemon'
make -s test-run DRY_RUN=1 STAGE=unit >"$OUT" 2>&1
! grep -q 'cache-owner\|hostPath' "$OUT" || fail "a stage without caches was given one"
ok 'and a stage without caches gets none'
printf 'stage.integration.cache = /work\n' >>"$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
sed -i.bak '/^stage.integration.cache = \/home/d' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect fail 'must be an absolute path' 'a cache over the work directory of the job is refused' make -s test-run DRY_RUN=1 STAGE=integration
sed -i.bak '/^stage.integration.cache/d' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
make -s test-run DRY_RUN=1 >"$OUT" 2>&1 || fail "the plan of every stage failed"
[ "$(grep -c 'appArmorProfile: {type: Unconfined}' "$OUT")" = 3 ] || fail "every stage container must be able to signal its children"
ok 'every stage container can signal its own children'
grep -q 'name: PRIMARY_FACILITATOR_FETCH_DEPTH, value: "1"' "$OUT" || fail "the fetch depth is not handed to the job"
ok 'the job is told how much history to fetch'
[ "$(grep -c '^    | kind: Job$' "$OUT")" = 3 ] || fail "expected three jobs"
ok 'one job per stage'
printf 'stage.integration.timeout_minutes = 120\n' >>"$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect 0 'activeDeadlineSeconds: 7200' 'a stage with its own time limit gets it' make -s test-run DRY_RUN=1 STAGE=integration
expect 0 'activeDeadlineSeconds: 3600' "a stage without one keeps the project's" make -s test-run DRY_RUN=1 STAGE=unit
sed -i.bak 's/^stage.integration.timeout_minutes = .*/stage.integration.timeout_minutes = soon/' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect fail 'must be a number of minutes' 'a time limit that is not a number is refused' make -s test-run DRY_RUN=1 STAGE=integration
sed -i.bak '/^stage.integration.timeout_minutes/d' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
sed -i.bak 's|^fetch_refs =.*|fetch_refs = main|' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect 0 'name: PRIMARY_FACILITATOR_FETCH_REFS, value: "main"' 'the job is told which other branches to fetch' make -s test-run DRY_RUN=1 STAGE=unit
printf 'lab-host-a 7000 13000 1000 13000\n' >"$NODES"
printf 'stage.lint.shards = 3\n' >>"$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect 0 'shard 3 of 3' 'a stage cut into shards is submitted as that many jobs' make -s test-run DRY_RUN=1 STAGE=lint
printf 'stage.lint.on_shard_failure = sometimes\n' >>"$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect fail 'on_shard_failure must be stop or finish' 'an unknown on_shard_failure is refused before anything is submitted' make -s test-run DRY_RUN=1 STAGE=lint
sed -i.bak 's/^stage.lint.on_shard_failure = .*/stage.lint.on_shard_failure = stop/' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect 0 'shard 3 of 3' 'on_shard_failure = stop is accepted' make -s test-run DRY_RUN=1 STAGE=lint
sed -i.bak '/^stage.lint.on_shard_failure/d' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
grep -qE 'run lint-[0-9a-f]{7}-[0-9a-f]{6}-s1:' "$OUT" && grep -qE 'run lint-[0-9a-f]{7}-[0-9a-f]{6}-s3:' "$OUT" || fail "the shards of a run are not named after one group id"
[ "$(grep -c 'primary-facilitator/group: "lint-' "$OUT")" = 9 ] || fail "every shard's job and pod must carry the group label"
[ "$(grep -c 'podAntiAffinity:' "$OUT")" = 3 ] || fail "the shards do not prefer nodes apart from each other"
ok 'the shards of one run share a group id and prefer different nodes'
expect 0 'stage unit of' 'a stage of one job has no group' make -s test-run DRY_RUN=1 STAGE=unit
! grep -q 'group:\|podAntiAffinity' "$OUT" || fail "a stage of one job must not carry a group"
ok 'a stage of one job carries no group and no anti-affinity'
sed -i.bak '/^stage.lint.shards/d' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect 0 'stage integration .* size small' 'with nothing free the run is submitted at the smallest size' make -s test-run DRY_RUN=1 STAGE=integration
expect 0 'size large' 'SIZE= overrides the choice' make -s test-run DRY_RUN=1 STAGE=integration STAGE=integration SIZE=large
expect fail "no size 'huge'" 'an unknown SIZE is refused' make -s test-run DRY_RUN=1 STAGE=integration SIZE=huge
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 3500 6000 3500 6000\n' >"$NODES"
expect 0 'stage integration .* size large' 'size_policy throughput with nobody waiting takes the largest size that fits' env SIZE_POLICY=throughput PRIMARY_FACILITATOR_WAITING=0 make -s test-run DRY_RUN=1 STAGE=integration
expect 0 'stage integration .* size small' 'size_policy throughput takes the smallest size while another run waits' env SIZE_POLICY=throughput PRIMARY_FACILITATOR_WAITING=2 make -s test-run DRY_RUN=1 STAGE=integration
grep -q 'another run waits for a node' "$OUT" || fail "the smaller size is not explained"
expect 0 'stage integration .* size small' 'size_policy throughput counts a run the scheduler left for want of room' env SIZE_POLICY=throughput PRIMARY_FACILITATOR_PENDING_PODS='False|0/3 nodes are available: 2 Insufficient cpu.' make -s test-run DRY_RUN=1 STAGE=integration
expect 0 'stage integration .* size large' 'size_policy throughput does not count a run placed and pulling, or one no node may take' env SIZE_POLICY=throughput PRIMARY_FACILITATOR_PENDING_PODS="$(printf 'True|\nFalse|0/3 nodes are available: 3 node(s) didn'"'"'t match Pod'"'"'s node affinity/selector.')" make -s test-run DRY_RUN=1 STAGE=integration
expect 0 'stage integration .* size large' 'size_policy speed ignores runs that wait' env SIZE_POLICY=speed PRIMARY_FACILITATOR_WAITING=2 make -s test-run DRY_RUN=1 STAGE=integration
expect 0 'size large' 'SIZE= overrides size_policy throughput' env SIZE_POLICY=throughput PRIMARY_FACILITATOR_WAITING=2 make -s test-run DRY_RUN=1 STAGE=integration STAGE=integration SIZE=large
expect fail 'size_policy must be speed or throughput' 'an unknown size_policy is refused' env SIZE_POLICY=fastest make -s test-run DRY_RUN=1 STAGE=integration
expect 0 'wave 1 of 1, run lint-' 'STAGES= runs just the stages named' make -s test-run DRY_RUN=1 STAGES="integration lint"
grep -q 'wave 1 of 1, run integration-' "$OUT" && ! grep -q 'run unit-' "$OUT" || fail "a stage that was not named ran, or a needed stage outside the set was waited for"
ok 'a stage needed by one of them but not named is taken as passed'
expect fail "no stage 'nope'" 'an unknown name in STAGES is refused' make -s test-run DRY_RUN=1 STAGES="unit nope"
echo 192.0.2.1 >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/primary"
expect 0 'name: PRIMARY_FACILITATOR_REGISTRY, value: "192.0.2.1:5000"' 'a job is told where the cluster registry is' make -s test-run DRY_RUN=1 STAGE=integration
grep -q -- '--insecure-registry=192.0.2.1:5000' "$OUT" || fail "the job's Docker daemon is not allowed to pull from the cluster registry"
ok "the job's own Docker daemon may pull from the cluster registry"
! grep -q -- '--registry-mirror' "$OUT" || fail "a job was pointed at an image cache nobody asked for"
grep -qF -- '--mtu=$mtu --default-network-opt=bridge=com.docker.network.driver.mtu=$mtu' "$OUT" && grep -qF 'mtu=$(cat /sys/class/net/eth0/mtu' "$OUT" || fail "the job's Docker daemon does not take the pod's packet size"
ok "the job's Docker daemon and every network it makes use the pod's packet size"
# The stage's containers are kept under the pod: the daemon moves itself into a child of its own
# cgroup and makes the sibling "stage" the parent of every container. The command is one shell
# line inside a YAML string in double quotes, so it may hold no double quote and must parse.
cmd=$(sed -n 's/^.*command: \["sh", "-c", "\(.*\)"\]$/\1/p' "$OUT" | grep 'exec dockerd' | head -n 1)
[ -n "$cmd" ] || fail "no command for the job's Docker daemon"
case $cmd in *'"'*) fail "the daemon's command holds a double quote and breaks its YAML string" ;; esac
# Kubernetes reads $$ in a command as an escaped $: the shell would never see its own pid.
case $cmd in *'$$'*) fail "the daemon's command holds \$\$, which Kubernetes turns into \$" ;; esac
sh -n <<<"$cmd" || fail "the daemon's command is not valid shell"
for want in 'exec dockerd $parent ' 'parent=--cgroup-parent=$own/stage' 'echo 0 >/sys/fs/cgroup$own/daemon/cgroup.procs' \
  '/sys/fs/cgroup$own/cgroup.subtree_control' 'echo 0 >/sys/fs/cgroup$own/memory.oom.group' 'echo -500 >/proc/self/oom_score_adj'; do
  case $cmd in *"$want"*) ;; *) fail "the job's Docker daemon does not keep the stage's containers under its pod (no: $want)" ;; esac
done
ok "the job's Docker daemon keeps the stage's containers under its pod, and its command parses"
ok 'without image_cache_port a job is given no cache'
expect 0 ' --registry-mirror=http://192.0.2.1:5001 --insecure-registry=192.0.2.1:5001' 'with image_cache_port the job asks the cache for public images first' \
  make -s test-run DRY_RUN=1 STAGE=integration IMAGE_CACHE_PORT=5001
expect fail 'must differ from registry_port' 'the cache cannot share the port of the registry' make -s test-run DRY_RUN=1 STAGE=integration IMAGE_CACHE_PORT=5000
expect 0 'primary-facilitator/role: primary' 'ON_PRIMARY=1 sends the run to the primary, past its taint' make -s test-run DRY_RUN=1 STAGE=integration ON_PRIMARY=1
grep -q 'key: CriticalAddonsOnly' "$OUT" && grep -q 'image: localhost:5000/primary-facilitator/example-project-runner' "$OUT" && grep -q 'size small' "$OUT" ||
  fail "a run on the primary needs the toleration, the image from localhost and the smallest size"
ok 'a run on the primary tolerates the taint, pulls from localhost and takes the smallest size'
expect 0 'priorityClassName: primary-facilitator-land' 'PRIORITY=land selects the landing class' make -s test-run DRY_RUN=1 STAGE=unit PRIORITY=land
expect fail 'PRIORITY must be' 'an unknown PRIORITY is refused' make -s test-run DRY_RUN=1 PRIORITY=urgent
expect fail "no stage 'nope'" 'an unknown STAGE is refused' make -s test-run DRY_RUN=1 STAGE=nope
printf 'stage.blank.command =\nstage.blank.cpus = 1\nstage.blank.memory = 1Gi\n' >>"$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect fail 'stage blank has no command' 'a stage without a command is refused before anything is submitted' make -s test-run DRY_RUN=1 STAGE=blank
grep -q 'Error 91' "$OUT" || fail "a stage without a command did not end as bad input (91)"
! grep -q 'kubectl apply' "$OUT" || fail "a job was planned for a stage without a command"
ok 'and it ends as bad input (91), never as a verdict'
sed -i.bak '/^stage\.blank\./d' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"

# What a stage is hungry for decides which measured node it leans to.
make -s test-run DRY_RUN=1 STAGE=lint >"$OUT" 2>&1 || fail "the plan of one stage failed"
! grep -q 'nodeAffinity' "$OUT" || fail "a stage that prefers nothing was given a preference"
P=$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf
mkdir -p "$PRIMARY_FACILITATOR_LOCAL_DIR/state/nodes"
printf 'cpu_single=1400\ndisk_sync_write_iops=100\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/nodes/lab-host-a.benchmark"
printf 'cpu_single=700\ndisk_sync_write_iops=400\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/nodes/lab-host-b.benchmark"
printf 'stage.lint.prefers = cpu\n' >>"$P"
expect 0 'weight: 100, preference: .*"lab-host-a"' 'a stage that prefers cpu leans to the node measured fastest per core' make -s test-run DRY_RUN=1 STAGE=lint
grep -q 'weight: 50, preference: .*"lab-host-b"' "$OUT" || fail "the slower node is not weighed in proportion"
grep -q 'preferredDuringScheduling' "$OUT" && ! grep -q 'requiredDuringScheduling' "$OUT" || fail "the preference must not be a demand"
ok 'it is a preference in proportion to the measurement, never a demand'
sed -i.bak 's/^stage.lint.prefers = cpu/stage.lint.prefers = disk/' "$P"
expect 0 'weight: 100, preference: .*"lab-host-b"' 'a stage that prefers disk leans to the fastest synchronous writes' make -s test-run DRY_RUN=1 STAGE=lint
# The primary taking tests (primary_schedulable = 1): a job may run on it, after the test nodes,
# beside what the stage prefers, in one node affinity.
expect 0 'nodeSelectorTerms: \[{matchExpressions: \[{key: primary-facilitator/role, operator: In, values: \[test, primary\]}\]}\]' \
  'with primary_schedulable = 1 a job may run on the test nodes or the primary' env PRIMARY_SCHEDULABLE=1 make -s test-run DRY_RUN=1 STAGE=lint
grep -q 'weight: 100, preference: {matchExpressions: \[{key: primary-facilitator/role, operator: In, values: \[test\]}\]}' "$OUT" ||
  fail "the test nodes are not preferred to the primary"
grep -q 'weight: 100, preference: .*"lab-host-b"' "$OUT" || fail "what the stage prefers was lost beside it"
[ "$(grep -c 'nodeAffinity:' "$OUT")" = 1 ] && ! grep -q 'role: test' "$OUT" || fail "the job is not given one node affinity, or a node selector still holds it to the test nodes"
ok 'the test nodes first, the primary when they are full, and the stage'"'"'s own preference kept'
expect 0 'primary-facilitator/role: test' 'without it a job stays on the test nodes' make -s test-run DRY_RUN=1 STAGE=lint
! grep -q 'requiredDuringScheduling' "$OUT" || fail "a job on the test nodes alone was given the primary's demand"
ok 'and is given nothing about the primary'
sed -i.bak 's/^stage.lint.prefers = disk/stage.lint.prefers = gpu/' "$P"
expect fail 'prefers must be cpu or disk' 'an unknown preference is refused' make -s test-run DRY_RUN=1 STAGE=lint
sed -i.bak '/^stage.lint.prefers/d' "$P"; rm -f "$P.bak"
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/nodes"
expect 0 'nodeSelectorTerms:' 'a stage that prefers nothing still may run on the primary when it takes tests' env PRIMARY_SCHEDULABLE=1 make -s test-run DRY_RUN=1 STAGE=lint
grep -q ' affinity:$' "$OUT" && grep -q 'preferredDuringScheduling' "$OUT" || fail "the affinity of a stage that prefers nothing is not complete"
ok 'with the test nodes preferred'
# A stage with a privileged Docker daemon could take over the machine it runs on: it stays off the
# primary, which holds the cluster's credentials, unless the operator says otherwise.
expect 0 'primary-facilitator/role: test' 'a stage that starts containers stays on the test nodes when the primary takes tests' env PRIMARY_SCHEDULABLE=1 make -s test-run DRY_RUN=1 STAGE=integration
! grep -q 'values: \[test, primary\]' "$OUT" || fail "a privileged job was let onto the primary"
ok 'it is never let onto the primary by primary_schedulable alone'
expect 0 'values: \[test, primary\]' 'primary_privileged_jobs = 1 lets it onto the primary as well' env PRIMARY_SCHEDULABLE=1 PRIMARY_PRIVILEGED_JOBS=1 make -s test-run DRY_RUN=1 STAGE=integration
takes() { (. scripts/lib/common.sh && . scripts/lib/project.sh && PROJECT=example-project && PROFILE=$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf && primary_takes "$1" && job_roles); }
[ "$(PRIMARY_SCHEDULABLE=1 takes lint)" = 'primary-facilitator/role in (test,primary)' ] || fail "the room of the primary is not counted for a job that may run there"
! PRIMARY_SCHEDULABLE=1 takes integration >/dev/null || fail "the room of the primary is counted for a privileged job"
! PRIMARY_SCHEDULABLE=1 PRIMARY_FACILITATOR_PIPELINE=p1 takes lint >/dev/null || fail "a pipeline's job may go to the primary"
! takes lint >/dev/null || fail "the primary takes jobs without primary_schedulable"
[ "$(. scripts/lib/common.sh && . scripts/lib/project.sh && PRIMARY_SCHEDULABLE=1 PRIMARY_FACILITATOR_TEST_NODES_ONLY=1 job_roles)" = 'primary-facilitator/role=test' ] ||
  fail "sizing a job that may not go to the primary still counts its room"
ok "the primary's room is counted for the sizes of exactly the jobs that may run there"

# The project's record of measurements, as text.
# One verdict per stage and commit. No cluster is contacted: a stage that has passed for the
# commit is answered before anything is asked of one.
SHA=$(git -C "$CO" rev-parse HEAD)
V=$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts/example-project/unit
R=$PRIMARY_FACILITATOR_LOCAL_DIR/state/runs/example-project
mkdir -p "$V" "$R"
KEY=$(printf '%s\n%s\n%s\n%s\n' "$(cat "$PRIMARY_FACILITATOR_LOCAL_DIR/state/images/example-project")" 'make test-unit' '' '' | cksum | cut -d' ' -f1)
printf 'run = unit-abc1234-0a0b0c\nkey = %s\nsize = small\nended = 2026-01-01T10:00:00Z\nfrom = lab-client\n' "$KEY" >"$V/$SHA"
: >"$R/unit-abc1234-0a0b0c.log"
expect 0 'verdict reused: stage unit of .* passed on 2026-01-01T10:00:00Z (asked for by lab-client)' 'a stage that passed for the commit is answered from that run, and nothing is started' make -s test-run STAGE=unit
expect 0 'nothing (wave 1 of 1): stage unit .* passed as run unit-abc1234-0a0b0c' 'test-run DRY_RUN says that it would start nothing' make -s test-run DRY_RUN=1 STAGE=unit
expect 0 'kubectl apply   (wave 1 of 1, run unit-' 'FRESH=1 asks for a new run' make -s test-run DRY_RUN=1 STAGE=unit FRESH=1
grep -q 'passed before, and that verdict is not reused: a new run was asked for (FRESH=1, --fresh) (run unit-abc1234-0a0b0c, 2026-01-01T10:00:00Z)' "$OUT" || fail "a run started beside a pass does not say why"
ok 'a run started beside a pass says why: --fresh'
expect 0 'kubectl apply   (wave 1 of 1, run unit-' 'verdict_reuse = off runs the stage again' make -s test-run DRY_RUN=1 STAGE=unit VERDICT_REUSE=off
grep -q 'not reused: verdict_reuse = off' "$OUT" || fail "a run started because reuse is off does not say so"
ok '... and verdict_reuse = off'
expect fail 'verdict_reuse must be passed or off' 'an unknown verdict_reuse is refused' make -s test-run DRY_RUN=1 STAGE=unit VERDICT_REUSE=sometimes
expect 0 'kubectl apply   (wave 1 of 1, run unit-' 'the stages of a pipeline run are never answered from an earlier verdict' env PRIMARY_FACILITATOR_PIPELINE=pipeline-1 make -s test-run DRY_RUN=1 STAGE=unit
! grep -q 'not reused' "$OUT" || fail "a pipeline's run, which never reuses, says why it did not"
ok "a pipeline's run, which never reuses a verdict, does not say so every time"
sed -i.bak 's/^key = .*/key = 1/' "$V/$SHA"
expect 0 'kubectl apply   (wave 1 of 1, run unit-' 'a verdict reached with another image or another stage does not answer' make -s test-run DRY_RUN=1 STAGE=unit
grep -q 'not reused: the runner image or the stage changed since (which, a verdict this old does not say)' "$OUT" || fail "a verdict from before the image was kept does not say what may have changed"
printf 'image = primary-facilitator/example-project-runner:old999\n' >>"$V/$SHA"
expect 0 'not reused: it was reached with runner image old999, and this run uses abc123' 'a verdict reached with another runner image names both' make -s test-run DRY_RUN=1 STAGE=unit
sed -i.bak2 's/^image = .*/image = primary-facilitator\/example-project-runner:abc123/' "$V/$SHA"
expect 0 "not reused: the stage's command, shards or inner_docker changed in the profile since" 'the same image and another key: the stage changed' make -s test-run DRY_RUN=1 STAGE=unit
mv "$V/$SHA.bak" "$V/$SHA"; rm -f "$V/$SHA.bak2"
rm "$R/unit-abc1234-0a0b0c.log"
expect 0 'kubectl apply   (wave 1 of 1, run unit-' 'nor one whose log is no longer kept' make -s test-run DRY_RUN=1 STAGE=unit
grep -q 'not reused: its log is no longer kept on the primary' "$OUT" || fail "a verdict whose log is gone does not say so"
ok '... and a verdict whose log is gone'
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m 'another commit'
: >"$R/unit-abc1234-0a0b0c.log"
expect 0 'kubectl apply   (wave 1 of 1, run unit-' 'another commit is another question' make -s test-run DRY_RUN=1 STAGE=unit
! grep -q 'not reused' "$OUT" || fail "a commit that never passed is said to have"
ok 'a commit with no pass says nothing of one'
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts"

# A run that was submitted and left is followed with test-wait: it must end with the run's own
# code. The cluster is a script here. (It once ended a passed run with 1: what was read from the
# job to keep its verdict ends without a newline.)
FAKE=$PRIMARY_FACILITATOR_LOCAL_DIR/fake-bin
mkdir -p "$FAKE" "$PRIMARY_FACILITATOR_LOCAL_DIR/state"
: >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig"
SHA=$(git -C "$CO" rev-parse HEAD)
cat >"$FAKE/kubectl" <<F
#!/bin/sh
case "\$*" in
  *"get job"*go-template*) printf 'unit|small|$SHA' ;;
  *"get pod "*go-template*) printf 'lab-host-a|unit|small|1600m+400m+|1536Mi+512Mi+|2026-01-01T10:00:00Z|2026-01-01T10:00:05Z|2026-01-01T10:01:05Z' ;;
  *"get pods"*) echo unit-wait-1-pod ;;
  *logs*) printf 'the stage ran\n[run-stage] used: cpu_seconds=10 memory_peak_mb=100 throttled_seconds=2\n[run-stage] inner used: cpu_seconds=50 memory_peak_mb=900 throttled_seconds=5\n' ;;
  *status.phase*) echo Succeeded ;;
  *terminated.exitCode*) echo 0 ;;
  *nodeName*) echo lab-host-a ;;
esac
exit 0
F
chmod +x "$FAKE/kubectl"
expect 0 '\[unit-wait-1\] PASSED' 'test-wait on a run that passed ends with 0' env PATH="$FAKE:$PATH" make -s test-wait RUN=unit-wait-1
grep -q '^run = unit-wait-1$' "$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts/example-project/unit/$SHA" || fail "a run followed with test-wait did not leave its verdict"
ok 'and its verdict is kept for the next request'
# Its line in the record: the whole pod's reservation (runner and Docker daemon), marked as a
# stage that starts containers; the summary then makes no size suggestion from the runner alone.
# The daemon is a sidecar, which the cluster lists among the init containers, not the containers:
# read from the containers alone the record kept the runner's share only (met: 0.8 CPU and 2 GiB
# recorded for a pod that reserved 4 CPU and 10 GiB). The fake cannot run the template, so the
# template is read here.
grep -q '{{range .spec.initContainers}}{{if .restartPolicy}}{{.resources.requests.cpu}}+{{end}}{{end}}{{range .spec.containers}}{{.resources.requests.cpu}}+{{end}}' scripts/test.sh &&
  grep -q '{{range .spec.initContainers}}{{if .restartPolicy}}{{.resources.requests.memory}}+{{end}}{{end}}{{range .spec.containers}}{{.resources.requests.memory}}+{{end}}' scripts/test.sh ||
  fail "what a run reserved is not read from its sidecars as well as its containers"
ok 'what a run reserved is read from its sidecars as well as its containers'

grep -q "$(printf 'unit-wait-1\tunit\tsmall\tlab-host-a\t2000\t2048\t5\t60\tpassed')" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv" || fail "the run's record does not carry what the whole pod reserved: $(tail -n 1 "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv")"
grep -q "$(printf '\t60\t1000\tprimary\tinner-measured\t7$')" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv" || fail "the containers' use was not added to the runner's: $(tail -n 1 "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv")"
grep -q "$(printf '\tcontainers\tthrottled_s$')" <<<"$(head -n 1 "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv")" || fail "the record has no column for the time held back by CPU limits"
ok 'and the time its runner and its containers were held back by their CPU limits, added'
# A record begun before that time was measured gains the column, and keeps its lines.
RT=$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv
{ printf 'ended\trun\tstage\tsize\tnode\treserved_millicpu\treserved_mb\tqueued_s\tseconds\tresult\tcpu_seconds\tmemory_peak_mb\tfrom\tcontainers\n'; tail -n +2 "$RT" | cut -f1-14; } >"$RT.old" && mv "$RT.old" "$RT"
sed -i.bak 's/^\(.*\)\tunit-wait-1\t/\1\tunit-wait-0\t/' "$RT" && rm -f "$RT.bak"
env PATH="$FAKE:$PATH" make -s test-wait RUN=unit-wait-1 >"$OUT" 2>&1 || fail "the second follow failed: $(tail -n 3 "$OUT")"
grep -q 'throttled_s$' <<<"$(head -n 1 "$RT")" && grep -q "$(printf '\tunit-wait-0\t')" "$RT" && grep -q "$(printf 'inner-measured\t7$')" "$RT" || fail "an older record did not gain the column: $(cat "$RT")"
ok 'an older record gains the column and keeps its lines'
# A record begun before the containers column had a header of 13 names over lines of 14: it is
# given today's header whole.
{ printf 'ended\trun\tstage\tsize\tnode\treserved_millicpu\treserved_mb\tqueued_s\tseconds\tresult\tcpu_seconds\tmemory_peak_mb\tfrom\tthrottled_s\n'; tail -n +2 "$RT"; } >"$RT.old" && mv "$RT.old" "$RT"
env PATH="$FAKE:$PATH" make -s test-wait RUN=unit-wait-1 >"$OUT" 2>&1 || fail "the third follow failed: $(tail -n 3 "$OUT")"
[ "$(head -n 1 "$RT")" = "$(printf 'ended\trun\tstage\tsize\tnode\treserved_millicpu\treserved_mb\tqueued_s\tseconds\tresult\tcpu_seconds\tmemory_peak_mb\tfrom\tcontainers\tthrottled_s')" ] || fail "a misnamed header was not put right: $(head -n 1 "$RT")"
ok 'a header that names the columns wrongly is put right'
grep -v "$(printf '\tunit-wait-0\t')" "$RT" >"$RT.new" && mv "$RT.new" "$RT"
ok 'a run records what its whole pod reserved, and what its containers used, added to the runner'"'"'s'
expect 0 'unit small on lab-host-a reserves 2048 MB and peaked at 1000 MB' 'the summary then suggests a size from the whole pod' env PATH="$FAKE:$PATH" make -s project-benchmark
! grep -q 'runner alone' "$OUT" || fail "a run whose containers were measured is still read as the runner alone"
# A run recorded without the containers' figures is still read as the runner alone.
sed -i.bak 's/\tinner-measured\t/\tinner\t/' "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv"; rm -f "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv.bak"
expect 0 'unit small on lab-host-a starts containers: USED_CPUS and PEAK_MB are its runner alone' 'an older record says so instead of suggesting a size' env PATH="$FAKE:$PATH" make -s project-benchmark
# Beside a run measured with its containers, such a record is left out of what was used, and
# the size is still judged from the measured one.
R=$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv
tail -n 1 "$R" | sed 's/unit-wait-1/unit-wait-2/; s/\tinner\t/\tinner-measured\t/' >>"$R"
expect 0 'unit small on lab-host-a: USED_CPUS and PEAK_MB are from its 1 run(s) with the containers measured; 1 earlier run(s)' 'a stage with both kinds of record is judged from the measured runs' env PATH="$FAKE:$PATH" make -s project-benchmark
grep -q 'unit small on lab-host-a reserves 2048 MB and peaked at 1000 MB' "$OUT" || fail "the measured run was not used for a size"
ok 'and its size is suggested from them'
# A stage the profile here does not know (a client's manifest brought it) is known by its runs:
# a record of it without its containers is not read as the whole suite.
sed -i.bak 's/\tunit\tsmall\t/\tapi\tsmall\t/; s/\tinner$/\t-/' "$R"; rm -f "$R.bak"
expect 0 'api small on lab-host-a: USED_CPUS and PEAK_MB are from its 1 run(s) with the containers measured; 1 earlier run(s)' 'a stage known only from its runs is read as one that starts containers' env PATH="$FAKE:$PATH" make -s project-benchmark
# The last runs narrowed to one stage or node: how a client finds the id of an older run.
expect 0 'Last runs of stage api on node lab-host-a:' 'benchmark narrows its last runs to a stage and a node' env PATH="$FAKE:$PATH" make -s project-benchmark STAGE=api NODE=lab-host-a LAST=1
{ grep -q 'unit-wait-2' "$OUT" && ! grep -q 'unit-wait-1' "$OUT"; } || fail "LAST=1 did not keep only the last run: $(sed -n '/^Last runs/,/^$/p' "$OUT")"
ok 'and to the last N of them'
expect 0 'Last runs on node lab-host-b:' 'a node with no runs lists none' env PATH="$FAKE:$PATH" make -s project-benchmark NODE=lab-host-b
! grep -q 'unit-wait-' "$OUT" || fail "runs on another node were listed"
ok 'and lists no run of another node'
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks"

# One run per stage and commit while it is going: a second request follows it.
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts"
G=$PRIMARY_FACILITATOR_LOCAL_DIR/state/going/example-project/unit
mkdir -p "$G"
KEY=$(printf '%s\n%s\n%s\n%s\n' "$(cat "$PRIMARY_FACILITATOR_LOCAL_DIR/state/images/example-project")" \
  "$(sed -n 's/^stage\.unit\.command = //p' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf" | head -n 1)" \
  "$(sed -n 's/^stage\.unit\.shards = //p' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf" | head -n 1)" \
  "$(sed -n 's/^stage\.unit\.inner_docker = //p' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf" | head -n 1)" | cksum | cut -d' ' -f1)
printf 'run = unit-going-1\njobs = unit-going-1\nkey = %s\nsize = small\ncpus = 2\nmemory = 4Gi\n' "$KEY" >"$G/$SHA"
CALLS=$PRIMARY_FACILITATOR_LOCAL_DIR/kubectl-calls
mv "$FAKE/kubectl" "$FAKE/kubectl-follow"
cat >"$FAKE/kubectl" <<F
#!/bin/sh
echo "\$*" >>"$CALLS"
case "\$*" in
  *"get job unit-going-1"*"metadata.name}|"*) printf 'unit-going-1|'; exit 0 ;;
  *"get job"*"metadata.name}|"*) exit 1 ;;
esac
exec "$FAKE/kubectl-follow" "\$@"
F
chmod +x "$FAKE/kubectl"
expect 0 '\[unit-going-1\] joined: stage unit' 'a request for a stage of a commit that is running follows that run' env PATH="$FAKE:$PATH" make -s test-run STAGE=unit
grep -q '\[unit-going-1\] PASSED' "$OUT" || fail "the joined run was not followed to its verdict"
! grep -q apply "$CALLS" || fail "a joined request submitted a job"
ok 'and nothing is submitted for it'
grep -q '^run = unit-going-1$' "$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts/example-project/unit/$SHA" || fail "the joined run's verdict was not kept"
ok "the joined run's verdict is kept"
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts"
expect 0 'is running as unit-going-1, which this request would follow' 'DRY_RUN says it would follow the run' env PATH="$FAKE:$PATH" make -s test-run STAGE=unit DRY_RUN=1
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts"
expect 0 'kubectl apply   (wave 1 of 1, run unit-' 'FRESH=1 starts another run beside one that is going' env PATH="$FAKE:$PATH" make -s test-run STAGE=unit DRY_RUN=1 FRESH=1
sed -i.bak 's/^jobs = .*/jobs = unit-gone-1/' "$G/$SHA"
: >"$CALLS"
expect 0 'kubectl apply   (wave 1 of 1, run unit-' 'a run that is no longer going is not joined' env PATH="$FAKE:$PATH" make -s test-run STAGE=unit DRY_RUN=1
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/going" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks" "$CALLS"

# The cluster stops answering while a run is followed (k3s restarting on the primary): the run is
# waited for, its log followed on, and its own code is its verdict. It was read as a pod gone:
# exit 93 for runs that went on to pass, and no record of them.
# While it is down every question fails, as it does for real.
CNT=$PRIMARY_FACILITATOR_LOCAL_DIR/phase-calls DOWN=$PRIMARY_FACILITATOR_LOCAL_DIR/cluster-down
cat >"$FAKE/kubectl" <<F
#!/bin/sh
refused() { echo 'The connection to the server 192.0.2.1:6443 was refused' >&2; exit 1; }
case "\$*" in
  *status.phase*)
    n=\$(cat "$CNT" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n >"$CNT"
    case \$n in
      1) echo Running ;;
      2) : >"$DOWN"; refused ;;
      3) refused ;;
      4) rm -f "$DOWN"; echo Running ;;
      *) echo Succeeded ;;
    esac
    exit 0 ;;
esac
[ ! -e "$DOWN" ] || refused
case "\$*" in
  *state.running.startedAt*) echo 2026-01-01T10:00:05Z; exit 0 ;;
  *logs*--since-time*) printf 'second half\n[run-stage] used: cpu_seconds=10 memory_peak_mb=100\n'; exit 0 ;;
  *logs*) printf 'first half\n'; exit 0 ;;
esac
exec "$FAKE/kubectl-follow" "\$@"
F
chmod +x "$FAKE/kubectl"
expect 0 '\[unit-wait-3\] PASSED' 'a run followed through a cluster that stopped answering ends with its own code' env PATH="$FAKE:$PATH" make -s test-wait RUN=unit-wait-3
grep -q 'does not answer' "$OUT" && grep -q 'answers again' "$OUT" || fail "the wait for the cluster was not said"
grep -q 'second half' "$PRIMARY_FACILITATOR_LOCAL_DIR/state/runs/example-project/unit-wait-3.log" && grep -q 'first half' "$PRIMARY_FACILITATOR_LOCAL_DIR/state/runs/example-project/unit-wait-3.log" || fail "the log was not followed on after the cluster answered again"
ok 'and its log is followed on from where it stopped'
grep -q "$(printf 'unit-wait-3\tunit\t')" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv" || fail "a run followed through an outage was not recorded"
ok 'and it is recorded'
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks" "$CNT" "$DOWN"

# A run that `cancel` stopped is cancelled, 130, not failed. Deleted while it ran, its runner was
# killed (137); deleted while it waited, its job was gone (93): both were called failures, and the
# killed one was recorded as exit-137 among the stage's runs (met: a client cancelled the stages of
# a commit it no longer needed).
cat >"$FAKE/kubectl" <<F
#!/bin/sh
echo "\$*" >>"$CALLS"
case "\$*" in
  *"get job unit-cancel-2 -o name"*)
    # Asked once by test-wait to see that the run exists; gone when the follower asks.
    n=\$(cat "$CNT" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n >"$CNT"
    [ \$n = 1 ] && { echo job.batch/unit-cancel-2; exit 0; }
    echo 'Error from server (NotFound): jobs.batch "unit-cancel-2" not found' >&2; exit 1 ;;
  *"get job unit-cancel-2 -o go-template"*) echo 'unit|small|1+|1Gi+|2026-12-11T20:00:00Z'; exit 0 ;;
  *"get job unit-cancel-2"*) exit 0 ;;
  *"get pods"*unit-cancel-2*) exit 0 ;;
  *delete*) echo 'job.batch "unit-cancel" deleted'; exit 0 ;;
  *status.phase*) echo Failed; exit 0 ;;
  *terminated.exitCode*) echo 137; exit 0 ;;
esac
exec "$FAKE/kubectl-follow" "\$@"
F
chmod +x "$FAKE/kubectl"
expect 137 '\[unit-cancel-1\] FAILED with exit code 137' 'a run killed by someone else, with no cancel, is still a failure' env PATH="$FAKE:$PATH" RUN=unit-cancel-1 scripts/test.sh wait
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks"
expect 0 'deleted' 'cancel marks a run before it deletes it' env PATH="$FAKE:$PATH" PRIMARY_FACILITATOR_CLIENT=lab-client make -s test-cancel RUN=unit-cancel-1
grep -q '^lab-client 20' "$PRIMARY_FACILITATOR_LOCAL_DIR/state/cancelled/example-project/unit-cancel-1" || fail "cancel did not say who cancelled the run"
grep -q 'delete job unit-cancel-1' "$CALLS" || fail "cancel did not delete the job"
expect 130 '\[unit-cancel-1\] cancelled by lab-client at 20' 'a run cancelled while it ran ends as cancelled, 130' env PATH="$FAKE:$PATH" RUN=unit-cancel-1 scripts/test.sh wait
grep -q '\[unit-cancel-1\] CANCELLED' "$OUT" && ! grep -q FAILED "$OUT" || fail "the cancelled run was called failed"
grep -q "$(printf 'unit-cancel-1\tunit\t.*\tcancelled\t')" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv" || fail "the cancelled run was not recorded as cancelled: $(tail -n 1 "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv")"
ok 'and it is recorded as cancelled'
expect 0 'cancelled' 'the summary lists it among the last runs' env PATH="$FAKE:$PATH" make -s project-benchmark
! grep -q '^unit .*lab-host-a' "$OUT" || fail "a cancelled run was counted among the stage's runs"
ok "but not among the stage's runs"
env PATH="$FAKE:$PATH" make -s test-cancel RUN=unit-cancel-2 >"$OUT" 2>&1 || fail "the second run could not be cancelled: $(tail -n 3 "$OUT")"
rm -f "$CNT"
expect 130 '\[unit-cancel-2\] cancelled by primary at 20' 'a run cancelled while it waited ends as cancelled, 130' env PATH="$FAKE:$PATH" RUN=unit-cancel-2 scripts/test.sh wait
# Its pod was gone before the follower could read it: the record takes what cancel read of the job.
grep -q '^facts -|unit|small|1+|1Gi+|2026-12-11T20:00:00Z|20' "$PRIMARY_FACILITATOR_LOCAL_DIR/state/cancelled/example-project/unit-cancel-2" || fail "cancel did not keep what the record needs of the run: $(cat "$PRIMARY_FACILITATOR_LOCAL_DIR/state/cancelled/example-project/unit-cancel-2")"
ok 'cancel keeps what the record needs of the run, read before it deletes it'
grep -q "$(printf 'unit-cancel-2\tunit\tsmall\t-\t.*\tcancelled\t')" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv" || fail "a cancelled run whose pod was gone is not recorded: $(cat "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project/runs.tsv")"
ok 'and a run cancelled before its pod could be read is still recorded as cancelled'
expect 0 'mark unit-cancel-3 cancelled under' 'DRY_RUN says what cancel marks and deletes' make -s test-cancel RUN=unit-cancel-3 DRY_RUN=1
[ ! -e "$PRIMARY_FACILITATOR_LOCAL_DIR/state/cancelled/example-project/unit-cancel-3" ] || fail "DRY_RUN left a mark"
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/cancelled" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks" "$CNT" "$CALLS"

# A run the cluster no longer has is answered from what the primary kept, never "no run here":
# that was read by a client as a red check on a change that was fine. The cluster here has no
# job and no pod at all.
cat >"$FAKE/kubectl" <<F
#!/bin/sh
case "\$*" in
  *"get job"*) echo 'Error from server (NotFound): jobs.batch not found' >&2; exit 1 ;;
  *"get pods"*) exit 0 ;;
esac
exit 1
F
chmod +x "$FAKE/kubectl"
GONE=$PRIMARY_FACILITATOR_LOCAL_DIR/state
mkdir -p "$GONE/cancelled/example-project" "$GONE/benchmarks/example-project" "$GONE/runs/example-project"
echo 'lab-client 2026-01-01T10:00:00Z' >"$GONE/cancelled/example-project/unit-gone-1"
expect 130 '\[unit-gone-1\] cancelled by lab-client at 2026-01-01T10:00:00Z' 'a run cancelled and gone is answered as cancelled, 130' env PATH="$FAKE:$PATH" RUN=unit-gone-1 scripts/test.sh wait
printf 'ended\trun\tstage\tsize\tnode\treserved_millicpu\treserved_mb\tqueued_s\tseconds\tresult\tcpu_seconds\tmemory_peak_mb\tfrom\tcontainers\n' >"$GONE/benchmarks/example-project/runs.tsv"
printf '2026-01-01T11:00:00Z\tunit-gone-2\tunit\tsmall\tlab-host-a\t1000\t1024\t0\t60\tpassed\t5\t50\tlab-client\t-\n' >>"$GONE/benchmarks/example-project/runs.tsv"
printf '2026-01-01T12:00:00Z\tunit-gone-3\tunit\tsmall\tlab-host-a\t1000\t1024\t0\t60\texit-2\t5\t50\tlab-client\t-\n' >>"$GONE/benchmarks/example-project/runs.tsv"
expect 0 '\[unit-gone-2\] ended at 2026-01-01T11:00:00Z, passed' 'a run removed after it passed is answered from its record, 0' env PATH="$FAKE:$PATH" RUN=unit-gone-2 scripts/test.sh wait
expect 2 '\[unit-gone-3\] FAILED with exit code 2' 'a run removed after it failed is answered with its own code' env PATH="$FAKE:$PATH" RUN=unit-gone-3 scripts/test.sh wait
printf '[run-stage] stage unit finished with exit code 3\n[run-stage] used: cpu_seconds=1 memory_peak_mb=2\n' >"$GONE/runs/example-project/unit-gone-4.log"
expect 3 'ended with exit code 3, as its kept log says' 'a run with only its log kept is answered from the log' env PATH="$FAKE:$PATH" RUN=unit-gone-4 scripts/test.sh wait
expect 93 'no cancel mark, no record, no log): not a verdict' 'a run of which nothing is kept is no verdict, 93, never a failure' env PATH="$FAKE:$PATH" RUN=unit-gone-5 scripts/test.sh wait
printf '2026-01-01T13:00:00Z\tunit-gone-6\tunit\tsmall\tlab-host-a\t1000\t1024\t0\t60\tout-of-memory\t5\t50\tlab-client\t-\t-\n' >>"$GONE/benchmarks/example-project/runs.tsv"
expect 93 'out-of-memory, as the primary recorded it' 'a run removed after it ran out of memory is no verdict, 93, as its follower ended it' env PATH="$FAKE:$PATH" RUN=unit-gone-6 scripts/test.sh wait
# A run cut into shards is asked for by its group id; what was kept is kept per shard.
for i in 1 2; do printf '2026-01-01T14:00:00Z\tunit-gone-7-s%s\tunit\tsmall\tlab-host-a\t1000\t1024\t0\t60\tpassed\t5\t50\tlab-client\t-\t-\n' "$i"; done >>"$GONE/benchmarks/example-project/runs.tsv"
expect 0 '\[unit-gone-7\] PASSED, all 2 shards' 'a gone run cut into shards passes when every shard was recorded passed' env PATH="$FAKE:$PATH" RUN=unit-gone-7 scripts/test.sh wait
printf '2026-01-01T15:00:00Z\tunit-gone-8-s1\tunit\tsmall\tlab-host-a\t1000\t1024\t0\t60\tpassed\t5\t50\tlab-client\t-\t-\n2026-01-01T15:00:00Z\tunit-gone-8-s10\tunit\tsmall\tlab-host-a\t1000\t1024\t0\t60\texit-2\t5\t50\tlab-client\t-\t-\n' >>"$GONE/benchmarks/example-project/runs.tsv"
echo 'lab-client 2026-01-01T15:00:00Z' >"$GONE/cancelled/example-project/unit-gone-8-s2"
expect 2 '\[unit-gone-8\] FAILED with exit code 2' 'a red shard is the verdict of a gone run, before a cancelled one' env PATH="$FAKE:$PATH" RUN=unit-gone-8 scripts/test.sh wait
grep -q '\[unit-gone-8-s2\] cancelled by lab-client' "$OUT" && grep -q '\[unit-gone-8-s10\] ended at' "$OUT" || fail "each shard's end was not said: $(cat "$OUT")"
ok 'and each shard says how it ended'
rm -rf "$GONE/cancelled" "$GONE/benchmarks" "$GONE/runs/example-project/unit-gone-4.log"

# The queue in plain words (scripts/queue.py): each run that waits, its place, the nodes it can
# never go to and why, what it waits behind, where and when it is expected. A cluster of three:
# the primary (closed to a stage with its own Docker daemon), a node that holds one such run, a
# node too small for it. One run of 4 CPU / 10 GiB runs for 30 minutes of its usual 60; two wait.
Q=$PRIMARY_FACILITATOR_LOCAL_DIR/queue
mkdir -p "$Q/state/benchmarks/example-project"
printf 'ended\trun\tstage\tsize\tnode\treserved_millicpu\treserved_mb\tqueued_s\tseconds\tresult\n' >"$Q/state/benchmarks/example-project/runs.tsv"
for s in 3500 3600 3700; do printf '2026-01-01T09:00:00Z\tunit-old\tunit\tsmall\tlab-host-b\t4000\t10240\t0\t%s\tpassed\n' "$s"; done >>"$Q/state/benchmarks/example-project/runs.tsv"
python3 - "$Q" <<'PY'
import json, sys
q = sys.argv[1]
def node(name, role, cpu, mem):
    return {"metadata": {"name": name, "labels": {"primary-facilitator/role": role}}, "spec": {},
            "status": {"allocatable": {"cpu": cpu, "memory": mem}, "conditions": [{"type": "Ready", "status": "True"}]}}
def pod(run, created, node=None, started=None):
    p = {"metadata": {"name": run + "-pod", "creationTimestamp": created,
                      "labels": {"primary-facilitator/run": run, "primary-facilitator/stage": "unit",
                                 "primary-facilitator/project": "example-project", "primary-facilitator/part": "run"}},
         "spec": {"priority": 1000, "nodeSelector": {"primary-facilitator/role": "test"},
                  "initContainers": [{"name": "docker", "restartPolicy": "Always", "securityContext": {"privileged": True},
                                      "resources": {"requests": {"cpu": "3200m", "memory": "8Gi"}}}],
                  "containers": [{"name": "runner", "resources": {"requests": {"cpu": "800m", "memory": "2Gi"}}}]},
         "status": {"phase": "Pending"}}
    if node:
        p["spec"]["nodeName"], p["status"] = node, {"phase": "Running", "startTime": started}
    return p
json.dump({"items": [node("lab-host-a", "primary", "10", "26Gi"), node("lab-host-b", "test", "7", "13Gi"),
                     node("lab-host-c", "test", "5", "6Gi")]}, open(q + "/nodes.json", "w"))
json.dump({"items": [pod("unit-run-1", "2026-01-01T09:00:00Z", "lab-host-b", "2026-01-01T09:30:00Z"),
                     pod("unit-run-3", "2026-01-01T09:50:00Z"), pod("unit-run-2", "2026-01-01T09:40:00Z")]},
          open(q + "/pods.json", "w"))
PY
queue() { PRIMARY_FACILITATOR_NODES_JSON=$Q/nodes.json PRIMARY_FACILITATOR_PODS_JSON=$Q/pods.json PRIMARY_FACILITATOR_NOW=$(date -d 2026-01-01T10:00:00Z +%s) python3 scripts/queue.py --state "$Q/state" --project example-project "$@"; }
expect 0 'place 1 of 2; behind unit-run-1 on lab-host-b (running 30 min, about 30 min left); expected on lab-host-b in about 30 min' 'the queue says what the first run waiting waits behind, where and when' queue
grep -q 'never on lab-host-a: the primary takes no run that starts its own Docker daemon (primary_privileged_jobs = 0 on the primary); lab-host-c: too small: 5 CPU / 6.0Gi for runs, the run asks 4 CPU / 10.0Gi' "$OUT" || fail "the queue did not say why two nodes are never used: $(cat "$OUT")"
ok 'and the nodes it can never go to, with why'
grep -q 'place 2 of 2; behind unit-run-1 on lab-host-b (running 30 min, about 30 min left), unit-run-2 (waiting ahead of it); expected on lab-host-b in about 1.5 h' "$OUT" || fail "the second run waiting was not put behind the first: $(cat "$OUT")"
ok 'the second waits behind the first, in the order the scheduler takes them'
expect 0 '"expected_node": "lab-host-b"' 'the queue as a list for a program' queue --json
# Machines differ, and so do the shards of a stage: the time is the one recorded on that node, for
# that shard, once three runs say it; other nodes' and shards' runs do not move it.
QR=$Q/state/benchmarks/example-project/runs.tsv
cp "$QR" "$Q/runs.saved"
for i in 1 2 3; do printf '2026-01-01T09:10:00Z\tunit-else-%s\tunit\tsmall\tlab-host-c\t4000\t10240\t0\t7200\tpassed\n' "$i"; done >>"$QR"
expect 0 'place 1 of 2; behind unit-run-1 on lab-host-b (running 30 min, about 30 min left)' 'the usual time is that of the node: slower runs elsewhere do not move it' queue
for i in 1 2 3; do printf '2026-01-01T09:20:00Z\tunit-cut-%s-s2\tunit\tsmall\tlab-host-b\t4000\t10240\t0\t2400\tpassed\n' "$i"; done >>"$QR"
sed -i.bak 's/unit-run-1"/unit-run-1-s2"/' "$Q/pods.json"
expect 0 'behind unit-run-1-s2 on lab-host-b (running 30 min, about 10 min left)' 'and that of the shard, for a stage cut into shards' queue
mv "$Q/pods.json.bak" "$Q/pods.json"
cp "$Q/runs.saved" "$QR"
# node_capacity reads the same JSON: allocatable, and free after what running pods requested.
cap() { PRIMARY_FACILITATOR_NODES_JSON=$Q/nodes.json PRIMARY_FACILITATOR_PODS_JSON=$Q/pods.json python3 scripts/queue.py --capacity "$@"; }
[ "$(cap test)" = "$(printf 'lab-host-b 7000 13312 3000 3072\nlab-host-c 5000 6144 5000 6144')" ] || fail "node capacity is wrong: $(cap test)"
ok 'node capacity: what each test node offers, and what is free of it after running pods'
[ "$(cap test,primary | head -n 1)" = 'lab-host-a 10000 26624 10000 26624' ] || fail "the primary is not counted when it takes runs: $(cap test,primary)"
ok 'node capacity counts the primary when it takes runs'
expect 0 'place 1 of 2' 'one line for one run, for a follower to say' queue --run unit-run-2 --line
cp "$Q/pods.json" "$Q/pods.keep"
python3 - "$Q/pods.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for p in d["items"]:
    if not p["spec"].get("nodeName"): p["spec"]["priorityClassName"] = "primary-facilitator-new-998"
json.dump(d, open(sys.argv[1], "w"))
PY
expect 0 '"priority": "new"' 'the queue names the priority without the rank' queue --json
mv "$Q/pods.keep" "$Q/pods.json"
! grep -q 'can never start' "$OUT" || fail "a run that a node can take was called impossible"
ok 'a run that one node can take is not marked as never starting'
# The one node that could take the runs is out of scheduling (maintenance): not impossible. It
# is too small for them: impossible, and the queue says so first.
cp "$Q/nodes.json" "$Q/nodes.saved"
python3 - "$Q" <<'PY'
import json, sys
q = sys.argv[1]
nodes = json.load(open(q + "/nodes.json"))
for n in nodes["items"]:
    if n["metadata"]["name"] == "lab-host-b":
        n["spec"]["unschedulable"] = True
json.dump(nodes, open(q + "/nodes.json", "w"))
PY
queue --run unit-run-2 --line >"$OUT" 2>&1
! grep -q 'can never start' "$OUT" || fail "a run that a node out of scheduling can take was called impossible"
ok 'a run that only a node out of scheduling can take is not marked as never starting'
grep -q 'no node in service can take it; lab-host-b (out of scheduling) could take it: on the primary, make node-resume' "$OUT" || fail "the queue did not name the node held back: $(cat "$OUT")"
ok 'the queue names the node that is held back, and the command that resumes it'
expect 0 '"held_back"' 'and in the list for a program' queue --json
[ "$(cap test)" = "$(printf 'lab-host-b 7000 13312 0 0\nlab-host-c 5000 6144 5000 6144')" ] || fail "a node out of scheduling is counted as free: $(cap test)"
ok 'node capacity: a node out of scheduling has nothing free, and still says what it offers'
[ "$(cap test --reserved | head -n 1)" = 'lab-host-b 7000 13312 3000 3072' ] || fail "--reserved lost what the pods of a held node reserve: $(cap test --reserved)"
ok 'node capacity --reserved still says what its pods reserve'
python3 - "$Q" <<'PY'
import json, sys
q = sys.argv[1]
nodes = json.load(open(q + "/nodes.json"))
for n in nodes["items"]:
    if n["metadata"]["name"] == "lab-host-b":
        n["spec"] = {}
        n["status"]["conditions"][0]["status"] = "Unknown"
json.dump(nodes, open(q + "/nodes.json", "w"))
PY
expect 0 'lab-host-b (not ready) could take it' 'the queue names a node that is off' queue --run unit-run-2 --line
[ "$(cap test | head -n 1)" = 'lab-host-b 7000 13312 0 0' ] || fail "a node that is off is counted as free: $(cap test)"
ok 'node capacity: a node that is off has nothing free'
# The primary takes such runs, and the stage's own node_label keeps this one off it.
cp "$Q/pods.json" "$Q/pods.saved"
python3 - "$Q" <<'PY'
import json, sys
q = sys.argv[1]
pods = json.load(open(q + "/pods.json"))
for p in pods["items"]:
    p["spec"]["affinity"] = {"nodeAffinity": {"requiredDuringSchedulingIgnoredDuringExecution": {"nodeSelectorTerms": [
        {"matchExpressions": [{"key": "primary-facilitator/role", "operator": "In", "values": ["test", "primary"]}]}]}}}
json.dump(pods, open(q + "/pods.json", "w"))
PY
expect 0 "never on lab-host-a: the stage's node_label keeps it to primary-facilitator/role=test" 'a run its node_label keeps off the primary is not blamed on the setting of the primary' queue --run unit-run-2 --line
mv "$Q/pods.saved" "$Q/pods.json"
python3 - "$Q" <<'PY'
import json, sys
q = sys.argv[1]
nodes = json.load(open(q + "/nodes.json"))
for n in nodes["items"]:
    if n["metadata"]["name"] == "lab-host-b":
        n["spec"] = {}
        n["status"]["allocatable"] = {"cpu": "3", "memory": "8Gi"}
json.dump(nodes, open(q + "/nodes.json", "w"))
PY
expect 0 '^can never start: no node of the cluster can ever take it' 'a run no node can ever take is marked first in its line' queue --run unit-run-2 --line
expect 0 '"impossible": true' 'and in the list for a program' queue --json
mv "$Q/nodes.saved" "$Q/nodes.json"
# A node with room in CPUs and memory, and one run with its own Docker daemon allowed at once:
# the second waits for the first, and the queue says that the limit is why.
python3 - "$Q" <<'PY'
import json, sys
q = sys.argv[1]
nodes, pods = json.load(open(q + "/nodes.json")), json.load(open(q + "/pods.json"))
for n in nodes["items"]:
    if n["metadata"]["name"] == "lab-host-b":
        n["status"]["allocatable"] = {"cpu": "16", "memory": "32Gi", "primary-facilitator/docker-runs": "1"}
for p in pods["items"]:
    p["spec"]["initContainers"][0]["resources"]["limits"] = {"primary-facilitator/docker-runs": "1"}
json.dump(nodes, open(q + "/nodes.json", "w")); json.dump(pods, open(q + "/pods.json", "w"))
PY
expect 0 'place 1 of 2; behind unit-run-1 on lab-host-b (running 30 min, about 30 min left); expected on lab-host-b in about 30 min; the node takes 1 run(s) with their own Docker daemon at once' 'with room in CPUs and memory, a run waits for the node'"'"'s limit on Docker daemons, and the queue says so' queue
rm -rf "$Q"

# Machines that node-poweroff took out of scheduling are put back once they have started again,
# and only those: not one still on the boot that was ended, not one that is off, not one held back
# by hand. The cluster here is a script that lists them and writes down what it is asked.
R=$PRIMARY_FACILITATOR_LOCAL_DIR/returned
mkdir -p "$R"
printf '#!/bin/sh\ncase "$*" in *"get nodes"*) printf "%%s\\n" "back|true|boot-1|boot-2|True" "going-down|true|boot-1|boot-1|True" "off|true|boot-1|boot-2|Unknown" "by-hand|true||boot-2|True" "working||boot-1|boot-2|True" ;; *) echo "$*" >>"%s/calls" ;; esac\n' "$R" >"$R/kubectl"
chmod +x "$R/kubectl"
KUBE=$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig
HAD_KUBE=1; [ -e "$KUBE" ] || { HAD_KUBE=0; mkdir -p "${KUBE%/*}"; : >"$KUBE"; }
expect 0 'back: switched on again; back in scheduling' 'a machine that has started again is put back into scheduling' env PATH="$R:$PATH" scripts/node.sh returned
[ "$(grep -c uncordon "$R/calls")" = 1 ] && grep -q 'uncordon back$' "$R/calls" || fail "the wrong machines were put back: $(cat "$R/calls")"
ok 'and no other: not one going down, off, held back by hand, or working'
grep -q 'annotate node/back primary-facilitator/power- primary-facilitator/power-boot-' "$R/calls" || fail "the note was left on the machine: $(cat "$R/calls")"
ok 'its note is removed'
rm "$R/calls"
env AUTO_RESUME=0 PATH="$R:$PATH" scripts/node.sh returned && env DRY_RUN=1 PATH="$R:$PATH" scripts/node.sh returned
[ ! -e "$R/calls" ] || fail "auto_resume = 0 or DRY_RUN changed the cluster: $(cat "$R/calls")"
ok 'auto_resume = 0 and DRY_RUN change nothing'
rm -rf "$R"

# node-resume puts back what this tool took out. A machine held back by hand carries no note: a
# bare node-resume leaves it and names the command that puts it back, and that command, with the
# machine named, does. The cluster is a script again: three machines, one noted, one held by hand.
mkdir -p "$R"
printf '#!/bin/sh\ncase "$*" in\n  *"get node/"*annotations*) case "$*" in *node/noted*) printf poweroff ;; esac ;;\n  *"get node/"*unschedulable*) case "$*" in *node/working*) ;; *) printf true ;; esac ;;\n  *"get nodes"*) printf "%%s\\n" "by-hand Ready,SchedulingDisabled" "noted Ready,SchedulingDisabled" "working Ready" ;;\n  *get*|*wait*) ;;\n  *) echo "$*" >>"%s/calls" ;;\nesac\n' "$R" >"$R/kubectl"
chmod +x "$R/kubectl"
CLUSTER_CONF=$PRIMARY_FACILITATOR_LOCAL_DIR/cluster.conf
printf 'node by-hand 192.0.2.41 agent agent 1 2Gi\nnode noted 192.0.2.42 agent agent 1 2Gi\nnode working 192.0.2.43 agent agent 1 2Gi\n' >>"$CLUSTER_CONF"
expect 0 'by-hand: out of scheduling, and not by this tool (held back by hand): make node-resume NODE=by-hand puts it back' 'node-resume names a machine held back by hand and the command that puts it back' env PATH="$R:$PATH" scripts/node.sh resume
grep -q 'noted: Ready and schedulable' "$OUT" || fail "the machine this tool took out was not put back"
[ "$(grep -c uncordon "$R/calls")" = 1 ] && grep -q 'uncordon noted$' "$R/calls" || fail "a bare node-resume put back the wrong machines: $(cat "$R/calls")"
ok 'and puts back only what this tool took out'
rm "$R/calls"
expect 0 'by-hand: Ready and schedulable' 'node-resume NODE= puts back the machine it names, held by hand or not' env NODE=by-hand PATH="$R:$PATH" scripts/node.sh resume
[ "$(grep -c uncordon "$R/calls")" = 1 ] && grep -q 'uncordon by-hand$' "$R/calls" || fail "node-resume NODE=by-hand did not put back that machine alone: $(cat "$R/calls")"
ok 'and no other'
rm "$R/calls"
expect 0 'no machine is waiting to be resumed' 'node-resume of a machine in scheduling changes nothing' env NODE=working PATH="$R:$PATH" scripts/node.sh resume
expect 0 'kubectl uncordon by-hand' 'node-resume DRY_RUN names what it would put back' env DRY_RUN=1 NODE=by-hand PATH="$R:$PATH" scripts/node.sh resume
[ ! -e "$R/calls" ] || fail "a machine in scheduling was touched, or DRY_RUN changed the cluster: $(cat "$R/calls")"
ok 'neither touches the cluster'
sed -i.bak '/^node by-hand /d; /^node noted /d; /^node working /d' "$CLUSTER_CONF" && rm -f "$CLUSTER_CONF.bak"
[ -s "$CLUSTER_CONF" ] || rm -f "$CLUSTER_CONF"
[ "$HAD_KUBE" = 1 ] || rm -f "$KUBE"
rm -rf "$R"

# A stage kept to some nodes by its node_label takes its size from those alone, and is refused
# when no node carries the label.
cp "$P" "$P.label"
echo 'stage.integration.node_label = disk=fast' >>"$P"
printf 'lab-host-a 7000 13000 7000 13000\nlab-host-b 3500 6000 3500 6000\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/label-nodes"
labelled() { env PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/label-nodes" PRIMARY_FACILITATOR_LABELLED_NODES="$1" make -s test-run DRY_RUN=1 STAGE=integration; }
expect 0 'stage integration .* at size large' 'the large size is taken when the node with the label has room for it' labelled 'lab-host-a '
expect 0 'stage integration .* at size small' 'and not when only a node without the label has' labelled 'lab-host-b '
expect fail 'no node this run may use carries that label' 'a stage whose node_label no node carries is refused' labelled ''
mv "$P.label" "$P"

# The primary keeps every run it submits: a detached follower of its own records the verdict and
# the logs, so a client whose connection drops does not take them with it. setsid is a script
# here that writes down what it was asked to start, and starts nothing.
expect 0 'keep unit-.* on the primary' 'DRY_RUN names the follower the primary keeps for the run' make -s test-run DRY_RUN=1 STAGE=unit
env PRIMARY_FACILITATOR_PIPELINE=pipeline-1 make -s test-run DRY_RUN=1 STAGE=unit >"$OUT" 2>&1 || fail "a pipeline's run could not be planned: $(tail -n 3 "$OUT")"
! grep -q 'on the primary: a follower' "$OUT" || fail "a pipeline's run was given a second keeper"
ok "a pipeline's runs are not kept twice: the pipeline run is already the primary's"
KEPT=$PRIMARY_FACILITATOR_LOCAL_DIR/setsid-calls
printf '#!/bin/sh\necho "PROJECT=$PROJECT RUN=$RUN PROFILE=$PRIMARY_FACILITATOR_PROFILE CWD=$(pwd) $*" >>"%s"\n' "$KEPT" >"$FAKE/setsid"
chmod +x "$FAKE/setsid"
# The cluster takes the job it is given: it reads the manifest whole, as kubectl apply does.
# Of the jobs of earlier runs, one is still going.
printf '#!/bin/sh\ncase "$*" in *apply*) cat >/dev/null ;; *"get jobs"*range*) printf "unit-live-1 "; exit 0 ;; esac\nexec "%s" "$@"\n' "$FAKE/kubectl-follow" >"$FAKE/kubectl"
# Marks of earlier runs: one whose job ended, one whose job is still going, one that ended but
# was written a moment ago. Submitting a run sweeps the first alone.
G=$PRIMARY_FACILITATOR_LOCAL_DIR/state/going/example-project/unit
mkdir -p "$G"
printf 'run = unit-ended-1\njobs = unit-ended-1\n' >"$G/0000000000000000000000000000000000000001"
printf 'run = unit-live-1\njobs = unit-live-1\n' >"$G/0000000000000000000000000000000000000002"
touch -t 202601010000 "$G/0000000000000000000000000000000000000001" "$G/0000000000000000000000000000000000000002"
printf 'run = unit-ended-2\njobs = unit-ended-2\n' >"$G/0000000000000000000000000000000000000003"
expect 0 'submitted: stage unit' 'a run submitted and left is submitted' env PATH="$FAKE:$PATH" make -s test-run STAGE=unit WAIT=0
[ ! -e "$G/0000000000000000000000000000000000000001" ] || fail "the mark of a run that ended was kept"
[ -e "$G/0000000000000000000000000000000000000002" ] || fail "the mark of a run still going was swept"
[ -e "$G/0000000000000000000000000000000000000003" ] || fail "a mark written a moment ago was swept"
[ -e "$G/$SHA" ] || fail "the new run has no mark"
ok 'submitting a run sweeps the marks of runs that ended, and only those'
grep -q '^PROJECT=example-project RUN=unit-[0-9a-f-]* .*scripts/test.sh wait$' "$KEPT" || fail "the primary did not start a follower of its own for the run: $(cat "$KEPT" 2>/dev/null)"
[ "$(wc -l <"$KEPT")" = 1 ] || fail "one run, $(wc -l <"$KEPT") followers"
ok 'the primary starts one detached follower of its own for each run it submits'
# It reads a copy of the profile kept beside it, from the repository's root: a client's request is
# served from a profile and a tree that are gone when it ends.
KEPT_RUN=$(sed -n 's/.* RUN=\([^ ]*\) .*/\1/p' "$KEPT")
grep -q " PROFILE=$PRIMARY_FACILITATOR_LOCAL_DIR/state/keepers/example-project/$KEPT_RUN.conf CWD=$PWD " "$KEPT" || fail "the follower reads a profile or a directory that may be gone: $(cat "$KEPT")"
cmp -s "$PRIMARY_FACILITATOR_LOCAL_DIR/state/keepers/example-project/$KEPT_RUN.conf" "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf" || fail "the follower's profile is not the run's"
ok "the follower keeps its own copy of the run's profile and starts from the repository's root"
# A cluster that does not answer which jobs are going sweeps nothing.
printf 'run = unit-ended-3\njobs = unit-ended-3\n' >"$G/0000000000000000000000000000000000000004"
touch -t 202601010000 "$G/0000000000000000000000000000000000000004"
printf '#!/bin/sh\ncase "$*" in *apply*) cat >/dev/null ;; *"get jobs"*range*) echo "The connection to the server was refused" >&2; exit 1 ;; esac\nexec "%s" "$@"\n' "$FAKE/kubectl-follow" >"$FAKE/kubectl"
expect 0 'submitted: stage unit' 'a run is submitted while the cluster does not say which jobs are going' env PATH="$FAKE:$PATH" make -s test-run STAGE=unit WAIT=0 FRESH=1
[ -e "$G/0000000000000000000000000000000000000004" ] || fail "marks were swept without an answer from the cluster"
ok 'and without an answer from the cluster it sweeps nothing'
# A limit on the runs with their own Docker daemon a node takes at once: each node that takes
# jobs carries the number as a countable resource, and such a job asks for one; without the
# setting nothing changes. Node lab-host-a has no number yet, lab-host-b has the right one.
PATCHED=$PRIMARY_FACILITATOR_LOCAL_DIR/patched APPLIED=$PRIMARY_FACILITATOR_LOCAL_DIR/applied
cat >"$FAKE/kubectl" <<F
#!/bin/sh
case "\$*" in
  *"get nodes"*docker-runs*) printf 'lab-host-a <no value>\nlab-host-b 1\n'; exit 0 ;;
  *"patch node"*) echo "\$*" >>"$PATCHED"; exit 0 ;;
  *apply*) cat >>"$APPLIED"; exit 0 ;;
  *"get jobs"*range*) exit 0 ;;
esac
exec "$FAKE/kubectl-follow" "\$@"
F
chmod +x "$FAKE/kubectl"
make -s test-run DRY_RUN=1 STAGE=integration >"$OUT" 2>&1 || fail "a stage could not be planned: $(tail -n 3 "$OUT")"
! grep -q 'docker-runs' "$OUT" || fail "without the setting a job asked for a docker-runs slot"
ok 'without docker_runs_per_node a job asks for no slot and no node is changed'
expect 0 'kubectl patch node lab-host-a --subresource=status: primary-facilitator/docker-runs = 1 ' 'DRY_RUN plans the number on the node that lacks it' env PATH="$FAKE:$PATH" DOCKER_RUNS_PER_NODE=1 make -s test-run DRY_RUN=1 STAGE=integration
! grep -q 'patch node lab-host-b' "$OUT" || fail "a node that has the right number was planned again"
grep -q 'requests: {cpu: [0-9]*m, memory: [0-9]*Mi, primary-facilitator/docker-runs: 1}' "$OUT" && grep -q 'limits: {memory: [0-9]*Mi, primary-facilitator/docker-runs: 1}' "$OUT" || fail "the job's Docker daemon does not ask for one slot: $(grep -n 'docker-runs' "$OUT")"
[ "$(grep -c 'docker-runs: 1}' "$OUT")" = 2 ] || fail "more than the Docker daemon asks for a slot"
[ ! -s "$PATCHED" ] || fail "DRY_RUN changed a node"
ok 'and the job of a stage with its own Docker daemon asks for one slot, on its daemon'
make -s test-run DRY_RUN=1 STAGE=unit >"$OUT" 2>&1 || true
expect 0 'submitted: stage integration' 'a run is submitted with the limit on' env PATH="$FAKE:$PATH" DOCKER_RUNS_PER_NODE=1 make -s test-run STAGE=integration WAIT=0 FRESH=1
grep -q 'patch node lab-host-a --subresource=status --type=json -p \[{"op":"add","path":"/status/capacity/primary-facilitator~1docker-runs","value":"1"}\]' "$PATCHED" || fail "the node was not given its number: $(cat "$PATCHED" 2>/dev/null)"
[ "$(wc -l <"$PATCHED")" = 1 ] || fail "a node was changed that had its number"
grep -q 'node lab-host-a takes at most 1 run(s) with their own Docker daemon at once' "$OUT" || fail "the change to the node was not said"
grep -q 'primary-facilitator/docker-runs: 1' "$APPLIED" || fail "the submitted job does not ask for its slot"
ok 'and the node that lacked it gets its number, said, before the job is submitted'
: >"$PATCHED"
printf 'node.lab-host-b.docker_runs = 2\n' >>"$PRIMARY_FACILITATOR_LOCAL_DIR/cluster.conf"
env PATH="$FAKE:$PATH" make -s test-run DRY_RUN=1 STAGE=integration >"$OUT" 2>&1 || fail "a node's own number could not be planned: $(tail -n 3 "$OUT")"
grep -q 'patch node lab-host-b .*docker-runs = 2 ' "$OUT" && grep -q 'patch node lab-host-a .*docker-runs = 1000 ' "$OUT" || fail "a node's own number, and no limit elsewhere, were not planned: $(grep 'patch node' "$OUT")"
ok "a node's own number turns the limit on; the other nodes carry 1000, no limit"
sed -i.bak '/^node\.lab-host-b\.docker_runs/d' "$PRIMARY_FACILITATOR_LOCAL_DIR/cluster.conf" && rm -f "$PRIMARY_FACILITATOR_LOCAL_DIR/cluster.conf.bak"
expect fail 'docker_runs_per_node must be a number' 'a limit that is not a number is refused' env PATH="$FAKE:$PATH" DOCKER_RUNS_PER_NODE=two make -s test-run DRY_RUN=1 STAGE=integration
rm -f "$PATCHED" "$APPLIED"
printf '#!/bin/sh\ncase "$*" in *apply*) cat >/dev/null ;; *"get jobs"*range*) printf "unit-live-1 "; exit 0 ;; esac\nexec "%s" "$@"\n' "$FAKE/kubectl-follow" >"$FAKE/kubectl"

# The follower outlives the command, and must not hold the command's output: a client's
# connection, and anything reading the command through a pipe, ends only when that output closes.
# Here the follower lasts 15 seconds and the command is read through a pipe.
printf '#!/bin/sh\nexec sleep 15\n' >"$FAKE/setsid"
# shellcheck disable=SC2016 # expanded by the inner shell
timeout 10 sh -c 'env PATH="$1:$PATH" make -s test-run STAGE=unit WAIT=0 FRESH=1 2>&1 | cat >/dev/null' sh "$FAKE" || fail "a run submitted and left did not return while its follower was running: the follower holds the command's output"
ok "a run submitted and left returns at once when read through a pipe: the follower holds none of its output"
rm -f "$KEPT" "$FAKE/setsid"
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/going" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/keepers"
rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR/state/verdicts" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/kubeconfig" "$FAKE"

# A stack kept for a client: planned as a job of its own, below every test run, never a run.
printf 'stack.command = docker compose up -d\nstack.ports = web:8080\nstack.cpus = 1\nstack.memory = 2Gi\nstack.idle_hours = 6\n' >>"$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
PROJECT=example-project DRY_RUN=1 scripts/test.sh stack-up >"$OUT" 2>&1 || fail "the stack could not be planned: $(tail -3 "$OUT")"
grep -q 'kept until unused for 6 hours' "$OUT" || fail "the stack's idle time is not the manifest's"
grep -q 'name: stack-primary' "$OUT" && grep -q 'primary-facilitator/part: stack' "$OUT" && ! grep -q 'primary-facilitator/part: run' "$OUT" || fail "the stack is not a job of its own, apart from the runs"
grep -q 'priorityClassName: primary-facilitator-stack' "$OUT" || fail "the stack is not below every test run"
grep -q 'privileged: true' "$OUT" || fail "the stack has no Docker daemon of its own"
grep -q 'exec sleep infinity' "$OUT" || fail "the stack does not stay up after its command"
ok 'a stack is planned as a job of its own with its own Docker daemon, below every test run, kept until unused'
sed -i.bak 's/^stack.idle_hours = 6/stack.idle_hours = soon/' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect fail 'stack.idle_hours must be a whole number' 'an idle time that is not hours is refused' env PROJECT=example-project DRY_RUN=1 scripts/test.sh stack-up
sed -i.bak '/^stack\./d' "$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf"
expect fail 'declares no stack.command' 'a project without a stack.command has none' env PROJECT=example-project DRY_RUN=1 scripts/test.sh stack-up

expect 0 'No run of this project has been recorded yet' 'project-benchmark says so when nothing was recorded' make -s project-benchmark
B=$PRIMARY_FACILITATOR_LOCAL_DIR/state/benchmarks/example-project
mkdir -p "$B" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/nodes"
printf 'cpus=8\nmem_gb=15\ncpu_single=1400\ncpu_all=8000\ndisk_sync_write_iops=700\nmeasured=2026-01-01\nbusy=0\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/state/nodes/lab-host-a.benchmark"
{
  printf 'ended\trun\tstage\tsize\tnode\treserved_millicpu\treserved_mb\tqueued_s\tseconds\tresult\tcpu_seconds\tmemory_peak_mb\tfrom\n'
  printf '2026-01-01T10:00:00Z\tunit-aaa-1\tunit\tlarge\tlab-host-a\t6000\t5120\t4\t1000\tpassed\t1100\t900\tprimary\n'
  printf '2026-01-01T11:00:00Z\tunit-bbb-2\tunit\tlarge\tlab-host-a\t6000\t5120\t5\t1200\texit-2\t1300\t1400\tlab-client\n'
  printf '2026-01-01T12:00:00Z\tunit-ccc-3\tunit\tlarge\tlab-host-a\t6000\t5120\t5\t800\tpassed\t-\t-\tprimary\n'
} >"$B/runs.tsv"
expect 0 '^unit  *large  *lab-host-a  *3  *2  *1000  *800  *1200  *6.0  *1.1  *5120  *1400$' 'project-benchmark sums a stage per size and node: runs, median, reserved against used' make -s project-benchmark
grep -q 'unit large on lab-host-a reserves 5120 MB and peaked at 1400 MB: 2304 MB would hold it' "$OUT" || fail "a size that reserves far more memory than it used is not pointed out"
grep -q 'unit large on lab-host-a reserves 6.0 CPUs and used 1.1' "$OUT" || fail "a size that reserves far more CPUs than it used is not pointed out"
ok 'project-benchmark points out a size that reserves far more than its runs used'
printf '2026-01-01T13:00:00Z\tunit-ddd-4\tunit\tlarge\tlab-host-a\t6000\t5120\t5\t300\tout-of-memory\t-\t-\tprimary\n' >>"$B/runs.tsv"
expect 0 'unit large on lab-host-a reserves 6.0 CPUs' 'project-benchmark still reads the CPUs of a size that ran out of memory' make -s project-benchmark
! grep -q 'unit large on lab-host-a reserves 5120 MB' "$OUT" || fail "less memory was suggested for a size that ran out of it"
ok 'and suggests no less memory for it'
sed -i.bak '/unit-ddd-4/d' "$B/runs.tsv" && rm -f "$B/runs.tsv.bak"
make -s project-benchmark >"$OUT" 2>&1
grep -q '^lab-host-a  *8  *15  *1400  *8000  *700  *2026-01-01' "$OUT" || fail "the machines as measured are not in the summary"
grep -q 'unit-bbb-2 .*exit-2 .*lab-client' "$OUT" || fail "the last runs are not listed"
ok 'the summary lists the last runs and the machines as measured'

# A run is followed by whoever waits for it; it is recorded once.
record() { (. scripts/lib/common.sh && . scripts/lib/project.sh && PROJECT=example-project && FACTS=$1 && ENDED='' && record_run "$2" "$3"); }
facts='lab-host-a|unit|large|6|5Gi|2026-01-02T10:00:00Z|2026-01-02T10:00:05Z|2026-01-02T10:10:05Z'
record "$facts" unit-zzz-9 0 || fail "a finished run could not be recorded"
PRIMARY_FACILITATOR_CLIENT=lab-client record "$facts" unit-zzz-9 0 || fail "a second follower of the run failed"
[ "$(grep -c 'unit-zzz-9' "$B/runs.tsv")" = 1 ] || fail "a run followed from two places is in the record twice"
grep -q "unit-zzz-9	unit	large	lab-host-a	6000	5120	5	600	passed	-	-	primary	-	-\$" "$B/runs.tsv" || fail "the run's line is not what it reserved and how long it took"
ok 'a run followed from two places is recorded once, by the first'
grep -q '^unit  *large  *lab-host-a  *4  *3 ' "$B/summary.txt" || fail "the summary was not written again with the run"
[ ! -e "$B/.recording" ] && [ -z "$(find "$B" -name 'summary.txt.*')" ] || fail "recording left something behind"
ok 'the summary is written again and nothing is left beside it'
mkdir "$B/.recording"
record "$facts" unit-yyy-8 2 || fail "a mark left by a killed follower stopped the next one"
grep -q 'unit-yyy-8	.*	exit-2	' "$B/runs.tsv" && [ ! -e "$B/.recording" ] || fail "a mark left by a killed follower was not passed and removed"
ok 'a mark left by a follower that was killed is passed and removed'
# Two followers that end together: the lock must hold (a mkdir lock did not, under uutils).
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
  record "$facts" "unit-par-$i" 0 & record "$facts" "unit-par-$i" 0 & wait
done
[ "$(grep -c 'unit-par-' "$B/runs.tsv")" = 12 ] || fail "two followers ending at once recorded a run twice ($(grep -c 'unit-par-' "$B/runs.tsv") lines for 12 runs)"
ok 'two followers ending at the same moment record the run once'
rm -rf "$B" "$PRIMARY_FACILITATOR_LOCAL_DIR/state/nodes"
# What a manifest may ask for, and the codes of a run that never became a job (9x: no verdict on the code).
PC=$PRIMARY_FACILITATOR_LOCAL_DIR/projects/example-project.conf
cp "$PC" "$PC.kept"
planned() { env DRY_RUN=1 PROJECT=example-project FRESH=1 "$@" scripts/test.sh run; }
printf 'stage.integration.node_label = primary-facilitator/role=primary\nstage.lint.node_label = primary-facilitator/role=primary\n' >>"$PC"
expect fail 'may not run on the primary' 'a stage with its own Docker daemon cannot label itself onto the primary' planned STAGE=integration PRIMARY_SCHEDULABLE=1
expect fail 'may not run on the primary' 'nor any stage onto a primary that takes no tests' planned STAGE=lint
expect 0 'primary-facilitator/role: "primary"' 'one that may run there still can' planned STAGE=lint PRIMARY_SCHEDULABLE=1
cp "$PC.kept" "$PC"
printf 'stage.lint.node_label = "primary-facilitator/role"=primary\n' >>"$PC"
expect fail 'must be key=value' 'a label written to slip past that is refused' planned STAGE=lint
cp "$PC.kept" "$PC"
{ grep -v '^fetch_refs' "$PC.kept"; printf 'fetch_refs = main", x: "y\n'; } >"$PC"
expect fail 'holds a quote or a backslash' 'a value that closes its quotes in the job is refused' planned STAGE=lint
cp "$PC.kept" "$PC"
expect 95 "no stage 'nope'" 'a stage there is none of ends with 95' planned STAGE=nope
printf 'lab-host-a 500 500 500 500\n' >"$PRIMARY_FACILITATOR_LOCAL_DIR/tiny"
expect 96 'fits no node this run may use' 'a stage no node can take ends with 96, not as a red test' planned STAGE=lint PRIMARY_FACILITATOR_NODES_FILE="$PRIMARY_FACILITATOR_LOCAL_DIR/tiny"
{ grep -v '^stage.lint.shards' "$PC.kept"; echo 'stage.lint.shards = many'; } >"$PC"
expect 91 'shards must be a number' 'a stage described wrongly ends with 91' planned STAGE=lint
cp "$PC.kept" "$PC"
for bad in ../../kubeconfig 'a b' -x; do
  expect 95 "is not a run's id" "'$bad' is no run: it would name another file" env PROJECT=example-project RUN="$bad" scripts/test.sh cancel
done
printf 'all %d checks passed\n' "$n"
