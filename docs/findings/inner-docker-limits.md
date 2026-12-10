# Finding: a stage's own containers ran outside its pod's limits

**Status: measured on a lab cluster of a primary and two test nodes (k3s, cgroup v2, containerd,
`docker:27-dind`), fixed in `scripts/test.sh` and checked with a trial job; the open points are
at the end.** What a stage with `inner_docker = 1` really used, why Kubernetes did not see it,
and what the job's Docker daemon now does.

## What was seen

- **A node reserved below its size was overloaded.** `runner-01`, 8 CPUs, 7 of them reserved by
  jobs, ran at a load of 7.5–9.4 (117 % busy in `make cluster-usage`) and 92 °C. The processes
  busy were the PHP workers of a stage's test stack.
- **What a stage reported against what its pod used.** One run of a stage that brings up a stack
  of seven containers:

  | | CPU-seconds | memory peak |
  |---|---|---|
  | the pod (`used:`) | 51 | 538 MB |
  | the stage's containers (`inner used:`) | 8504 | 4328 MB |

  Kubernetes scheduled, limited and evicted on the first line only.
- **Where those containers were.** On the node their processes were in `/docker/<id>`, at the root
  of the node's cgroup tree, beside `kubepods.slice`, not under it. 80 such cgroups were on one
  node while its jobs ran.

## Why

1. The job's Docker daemon is a privileged sidecar. On this cluster a privileged container
   shares the node's cgroup namespace: `/proc/self/cgroup` in the sidecar names the full path
   from the node's root, and `/sys/fs/cgroup` is the node's tree, writable.
2. `dockerd` with its default driver (cgroupfs) puts each container in `/docker/<id>` below the
   root it sees. Seen from the node's namespace, that is the node's root.
3. So the pod's memory limit and CPU share held for `dockerd` and nothing it started. The
   comment in the manifest ("the containers the stage starts run inside the daemon's container")
   described the intent, not what happened.

The image's own `dind` script is meant to handle nesting, but it moves every process of the
cgroup it sees as its root into a child; in the node's namespace that is the node's processes.
It is not used, and must not be.

## What the daemon does now

At its start, in the same shell that becomes `dockerd`:

1. reads its own cgroup from `/proc/self/cgroup`;
2. moves itself into a child, `daemon` (a cgroup with children may hold no process of its own);
3. turns the memory group kill off for its container's cgroup (see below) and lowers its own
   `oom_score_adj` to -500;
4. opens the controllers below its container (`cpuset cpu io memory pids`);
5. starts `dockerd --cgroup-parent=<its cgroup>/stage`.

Every container of the stage is then under the pod: the sidecar's memory limit is the limit of
the stack as a whole, and its CPU request is the stack's share when the node is busy. Where this
cannot be done (cgroup v1, a read-only tree) the daemon starts as before and its log says
`the stage containers could not be kept under this pod and run outside its limits`.

## Met while fixing it

- **`$$` does not reach the shell.** Kubernetes reads `$$` in a container's command as an escaped
  `$`; the shell wrote `$` into `cgroup.procs`, stayed where it was, and the daemon started as
  before, silently. The move writes `0`, which means the writer itself. The test refuses a `$$`.
- **One container over the limit killed the whole stack.** Kubernetes sets `memory.oom.group = 1`
  on a container's cgroup. With the stage's containers inside it, the trial container that went
  over took `dockerd` and every other container with it, and the stage read `Cannot connect to the
  Docker daemon`. With the group kill off, the kernel kills one process.
- **That process would have been `dockerd`.** Kubernetes gives a burstable container's processes
  `oom_score_adj` 468; the containers `dockerd` starts get 0. The shell lowers its own to Docker's
  usual -500 before it becomes `dockerd`.

The trial (a 384 MiB sidecar, one idle container, one that reads 700 MB into memory): the large
one ended `OOMKilled=true`, exit 137; the idle one and the daemon stayed up; the pod's cgroup
counted one OOM kill, so the limit that acted was the pod's.

## What it changes for a project

- A stack that used more memory than the daemon's share (`PRIMARY_FACILITATOR_DOCKER_MEMORY_MB`)
  used to get it from the node, unseen. It is now killed for memory, and the end of the stage's
  log names the container (`oom`, `exit=137`). Limits that add up to no more than the share
  (runbook 3, C3b) were always the contract; now they are enforced.
- When the node is busy the stack gets its request's share of CPU, not what it can take.
- Reservations now mean what they say, so the cluster no longer packs more onto a node than it
  holds.

## Open

- **Sizes chosen from what was measured.** `inner used:` is recorded per run, and the summary of
  `project-benchmark` suggests a size from the measured runs alone (0.2.4); a stage's sizes are
  still written by hand. Runs measured before this change may show more than the share. Until
  0.2.4 the record kept the runner's reservation alone, the daemon being a sidecar listed with
  the init containers: 0.8 CPU and 2 GiB recorded for a pod that reserved 4 CPU and 10 GiB.
- **The CPU of the stage's containers has no ceiling,** only a share, as for the runner: idle
  CPU on a node is still used.
- **Other clusters.** On one whose privileged containers get a private cgroup namespace,
  `/proc/self/cgroup` reads `/` and the same steps nest at the namespace's root, as the `dind`
  script does; that case has not been run.
