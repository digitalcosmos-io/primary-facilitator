# Implementation plan — from empty lab to supervised test cluster

The order in which the pieces get built, what each stage changes and where, and how to tell it
is done. Stages are small enough to run, test on one machine and commit separately.
Shape and reasons: `docs/cluster-bootstrap.md`, `docs/findings/pipeline-runner-models.md`,
`docs/earlier-design/dispatch-model.md`.

State: **done** = run for real · **written** = code exists and is tested, not yet run for real
· **planned** = no code.

| # | Stage | Make group | State |
|---|---|---|---|
| 0 | Initialise the primary | `primary-*` | done (`primary-install` planned) |
| 1 | Add and enrol machines | `node-*` | done |
| 2 | Prepare machines | `node-*` | partly done (measuring tools, start-up unit, survey, benchmark, fans; firewall and time sync planned) |
| 3 | Form the cluster | `cluster-*` | done (`leave` proven; `destroy` written) |
| 4 | Cluster services | `cluster-*` | done (per-node caches built as `stage.<name>.cache`, no make target) |
| 5 | Register a project | `project-*` | done |
| 6 | Runner image | `image-*` | done |
| 7 | Tests as jobs | `test-*` | core done |
| 8 | Supervisor (optional, see the integration track) | `supervisor-*` | planned |
| 9 | Day-two operations | `cluster-*`, `node-*` | partly written |
| I1–I5 | Integration track: `primary-facilitator`, the manifest, the consumer kit | `primary-facilitator` | done from a real project's directory |
| I6 | A first real consumer | `primary-facilitator` | in use for one stage; its suites that start containers are next |
| I7–I8 | Autonomy and safety, release | `primary-facilitator` | planned; the design for several clients is `docs/filling-the-cluster.md` |

Rules for every stage: targets are `<group>-<action>`; each supports `DRY_RUN=1` and is safe to
repeat; everything real stays under `config/local/`; on a node, only things this tool created are
touched; each stage that first meets real hardware ends with a note in `docs/findings/`.

## 0. Initialise the primary

The primary facilitator is the operator's machine: it holds the fleet key, runs the k3s server,
the agent sessions and the supervisor.

| Command | Does |
|---|---|
| `primary-init` | **Done.** Create `config/local/` with its layout and permissions; create `cluster.conf` from the template if absent; create the fleet key; record this machine's LAN address (`PRIMARY_ADDR=` or detected from the routing table). Changes nothing outside the checkout; repeating it changes nothing. |
| `primary-check` | **Done.** Read-only table, one row per check, `ok` / `warn` / `FAIL` / `info`, non-zero exit on any `FAIL`: configuration and key present and private, `config/local/` ignored by git, OS, memory, disk, clock, suspend-on-idle, OpenSSH 8.4+, `curl`, `git`, `sudo`, `kubectl`, Docker, the agent and code-host commands named in the configuration, the recorded address really being this machine's, no foreign k3s, ports free, no overlap with the pod and service ranges. Installs nothing. Not yet: verifying the sign-ins, which needs a network call per provider. |
| `primary-install` | Planned. Install the missing system packages named by `primary-check` (asks for sudo once; prints the package list first). Sign-ins stay manual and are only verified. |

Done when: `primary-check` is all green on a fresh Ubuntu LTS machine after `primary-install`.
`node-enroll` still creates the key if `primary-init` was skipped; both use the same code.

## 1. Add and enrol machines — done

`node-add`, `node-enroll`, `node-check`, `node-forget`, `node-list`.

## 2. Prepare machines

Principle: **a node gets k3s and nothing else.** Toolchains live in the runner image, not on the
host. This stage only removes reasons for the install to fail or misbehave.

| Command | Does |
|---|---|
| `node-prepare` | For each node, only where `node-check` reports the gap: install `curl` and the firewall helper k3s expects; if a host firewall is active, allow 6443/tcp, 10250/tcp and 8472/udp **from the other nodes' addresses only**; make sure time synchronisation is on; write the container-registry mirror setting (stage 4). Every change is listed first and recorded on the node in one file so `node-forget` can undo it. |
| `node-check` (extended) | Adds: host firewall state, time sync, internet reachability for the installer, memory and CPU already used by what runs there (input for the reserve). |

**Built so far** (the firewall and time parts above are not): `node-prepare` installs the
measuring tools and one marked start-up unit (fan driver, processor governor) and removes the
unit with `UNDO=1`; `node-survey` gathers what each machine is; `node-benchmark` measures it;
`node-fan` shows and raises the lowest fan speed where the hardware allows. Everything is kept
per machine on the primary and used by `pipeline-plan`.

Not done here: disabling swap, changing Docker, kernel upgrades. If k3s needs one of them on a
given host, `node-check` says so and the operator decides.

Done when: a node that failed `node-check` passes after `node-prepare`, and `node-forget` on a
prepared node leaves no file or firewall rule behind.

## 3. Form the cluster — done; taking a machine out proven, removing the cluster written

`cluster-init`, `cluster-join`, `cluster-status`, `cluster-leave`, `cluster-destroy`.

Result of the first real run: `docs/findings/k3s-beside-docker.md`. Steps 3 and the
Compose part of step 2 are still open. The order that was followed, on the primary plus **one** node:
1. `cluster-init`, `cluster-join NODE=…`, `cluster-status`.
2. On the node, with its usual Docker workload running: do existing containers still reach the
   network, are published ports still served, what does idle k3s cost in memory.
3. `cluster-leave`, then compare the node with its state before (packages, firewall rules,
   interfaces, files under `/etc`, `/var/lib/rancher`).
4. Write `docs/findings/k3s-beside-docker.md`; only then join the rest.

## 4. Cluster services — done

What every project's jobs rely on. Manifests under `runners/k8s/`, all labelled
`primary-facilitator/part=…`.

| Command | Does |
|---|---|
| `cluster-services` | **Done.** Apply `runners/k8s/base/`: the facilitator's namespace and four priority classes (`primary-facilitator-land` > `primary-facilitator-fix` > `primary-facilitator-new` > `primary-facilitator-stack`, the last for a stack kept to work against), so a merge-blocking run is scheduled before a speculative one. A higher class jumps the queue but never evicts a run already executing. |
| `cluster-registry` | **Done.** Run an image registry on the primary (`runners/k8s/registry/`, data under `/var/lib/primary-facilitator`), and write each node's k3s registry mapping so the name `registry.primary-facilitator.internal` resolves to the primary. Restarts a node's agent only when its mapping changed. Images are pushed from the primary to `localhost:<port>/<name>:<tag>` and used by pods as `registry.primary-facilitator.internal/<name>:<tag>`. `cluster-join` writes the same mapping, so a node added later needs nothing extra. |
| `stage.<name>.cache` | **Done**, instead of a `cluster-cache` command: directories a stage names (package manager caches) are kept per node under `/var/lib/primary-facilitator/cache` and mounted into its jobs. A job must pass without them. |

Decided here: a plain registry on the primary rather than k3s's embedded mirror — one well-known
moving part, no extra port between nodes, and pushing to `localhost` needs no change to the
primary's Docker settings. **The registry is plain HTTP without authentication**: anyone on the
LAN can push an image that pods will then run. Acceptable on a trusted lab network only.

Moved to later stages, where they belong: refusing a job without resource requests is a quota
on each project's namespace (stage 5); removing finished jobs is a field of the job (stage 7).

Proven on the first lab: an image built on the primary ran as a pod on every lab node, pulled
over the LAN (`docs/findings/k3s-beside-docker.md`).

## 5. Register a project — done

| Command | Does |
|---|---|
| `project-add NAME=… [CHECKOUT=…]` | **Done.** Create `config/local/projects/<name>.conf` from `config/project.example.conf`, taking the repository and default branch from the checkout. |
| `project-list` | **Done.** The registered projects. |
| `project-check [PROJECT=…]` | **Done.** Walk `docs/project-contract.md` against the profile and the project's checkout, one row per item: `ok` (verified here), `decl` (declared, cannot be verified here), `gap` (missing, falls back to typing), `warn`, `MISS` (required; non-zero exit). Verifies that each prompt is a command the checkout really carries, that each command resolves, that each stage's requests fit on the cluster's nodes and on how many, and that each named secret file exists. This is the "is it prepared for agentic workflows" answer. Reads only; `make -n` is the strongest thing it runs. |
| `project-sync [PROJECT=…]` | **Done.** Create the namespace `primary-facilitator-<name>` with a quota on requests — which makes a pod without CPU and memory requests impossible to create — and load the secret files the profile names from `config/local/secrets/<name>/` into cluster secrets. Values are read by `kubectl` from the files; they never pass through arguments, output or `DRY_RUN`. |

The profile is the same `key = value` format as `cluster.conf`, so the shell commands need no
YAML parser. The pipeline is the project's (hard rule 3): the profile names stages, the
facilitator invents none.

```
stage.unit.command = make test-unit
stage.unit.cpus = 2
stage.unit.memory = 4Gi

stage.integration.command = make test-integration
stage.integration.needs = unit
stage.integration.cpus = 4
stage.integration.memory = 6Gi
stage.integration.inner_docker = 1
```

`project-capacity [PROJECT=…]` — **done**, read-only: free CPU and memory per node, each stage
size's fit, how many runs the cluster holds at once, and the size a run submitted now would get
(the largest that fits a node's free capacity, else the smallest, queued). A stage may declare
several sizes; why, and what the project must provide for a size to mean anything, is
`docs/findings/stack-sizing.md`.

Learned from the first real project:

- **A project may already split its verification into independent segments** with a map from
  paths to segments, serialised today only by a host-wide lock. Each segment is a natural
  stage; one job per changed segment is where the cluster's parallelism will come from. Start
  with the project's single "verify what changed" command as one stage, then split.
- **Verification inputs can be production-shaped credentials.** Loading them into the cluster
  copies them to every node that runs a job. `project-sync` therefore loads only what the profile
  names, and naming them is the operator's decision, not a default.
- **A non-interactive setup command is the usual gap** (`warn`): it blocks the runner image
  (stage 6), not registration.

## 6. Runner image — done

The image a test job runs in (`runners/image/`). It holds a toolchain and the stage runner,
never source code or credentials.

| Command | Does |
|---|---|
| `image-build [PROJECT=…]` | **Done.** Build from the profile: `image_base`, then git, make, curl and the Docker client with Compose, then `toolchain_apt`, then the `image_setup` script (a file in the checkout or next to the profile, for what packages cannot provide). The tag is a hash of every input, so an unchanged profile rebuilds nothing and a changed one never overwrites an image a running job uses. |
| `image-push [PROJECT=…]` | **Done.** Push it to the cluster registry and confirm the registry lists it. |
| `image-list` | **Done.** Per project: the current image, built here or not, in the registry or not. |

The image's entrypoint is the **stage runner** (`runners/image/run-stage.sh`), which is all a job
does: fetch one commit, place the secret files the job mounted, wait for the job's private
Docker daemon when it has one, run one stage command, exit with its code. A fetch failure, bad
input and a daemon that never came up have their own exit codes (90, 91, 92) so they are never
mistaken for a failing test. A code-host token reaches git through an askpass helper: it is
never an argument, never in the remote URL, never in the log. Jobs run as an unprivileged user.

Proven: the test builds an image and runs a stage from a throwaway repository inside it
(`make dev-test`); on the first lab, a project's image with a pinned language runtime was pulled
and run by a lab node.

## 7. Tests as jobs — core done

One run = one commit × one stage = one pod, removed a day after it finishes. The job manifest
is generated by `scripts/test.sh`; `make test-run DRY_RUN=1` prints it.

| Command | Does |
|---|---|
| `test-run [REF=HEAD] [STAGE=…] [SIZE=…] [PRIORITY=new\|fix\|land] [WAIT=0]` | **Done.** Resolve the ref to a commit in the checkout (any worktree's commit works), take the stages in `needs` order, choose each one's size from free capacity, submit, stream the log, exit with the verdict. `WAIT=0` submits and returns. This is the one command an agent calls instead of running the gate locally. |
| `test-status` | **Done.** Runs with stage, size, state, node, duration and exit code. |
| `test-logs RUN=…` · `test-cancel RUN=…` | **Done.** |
| `test-queue` | **Done.** Per node: allocatable and free; per project: running, pending, passed, failed; why a pending run waits. |

How a job is built:

- **Requests are the chosen size; memory is also the limit; CPU has no limit**, so a run on an
  idle node finishes sooner. The job is told `PRIMARY_FACILITATOR_SIZE`, `PRIMARY_FACILITATOR_CPUS`,
  `PRIMARY_FACILITATOR_MEMORY_MB`.
- **A stage with `inner_docker = 1` gets a private Docker daemon** as a sidecar that starts
  before the runner and stops with it. It takes four fifths of the size (the stage's containers
  run inside it). The runner reaches it over a socket in a shared volume, never the network;
  the working directory is shared too, so bind mounts in the project's Compose files resolve.
  This is the one privileged container, and why lab machines should be dedicated.
- **The commit comes from** the code host (`pipeline_source = pushed-ref`, a token in the
  project's `env` secret when the repository is private) **or from the primary**
  (`pipeline_source = primary`): `project-sync` then runs a read-only git service in the
  project's namespace over the primary's checkout, reachable from pods only, so unpushed
  commits can be tested and no token leaves the primary.
- **The stage container is not confined by the runtime's default AppArmor profile**, which on
  some nodes refuses a process a signal to its own child; without this `timeout` and every
  test harness that stops a helper hang (`docs/findings/first-test-jobs.md`).
- **The deadline counts from when the pod starts**, not from submission: a queued run does not
  time out in the queue.

First real runs: `docs/findings/first-test-jobs.md`.

Added since the first runs, each from something that went wrong for real:

- **Fetch depth is a profile setting** (`fetch_depth`: 1 the commit alone, N commits back, 0
  everything). A project's gates that read history or other refs failed on a single commit.
- **The fetch is retried for a quarter of a minute.** A network policy admits a new pod a couple
  of seconds after it starts, and a job fetches at once.
- **A run that cannot pull its image is cancelled after two minutes**; **out of memory and the
  time limit are reported as infrastructure** (exit 93, with a hint to use a larger size), not
  as a failing test.
- **A run's log is kept on the primary** (`config/local/state/runs/`), so `test-logs` answers
  after the pod is gone.
- **The source service mounts only the repository's `.git` directory**, and a network policy
  admits only its own namespace. Both verified on the cluster.

- **Other branches reach a job** (`fetch_refs`: each becomes `origin/<branch>`), and a job has a
  neutral git identity. Run for real on the primary (`--on-primary`); not yet on a test node.

- **Stages that do not need each other run side by side**: `test-run` submits them as one wave
  and starts the next wave when all of it passed. Tested as a plan; not yet run on the cluster.

- **A run killed for memory is retried once at the next size up**, and removed from the
  cluster at once. Run for real.
- **`ON_PRIMARY=1` / `--on-primary` runs a stage on the primary itself**, for when the lab is
  off. Run for real; it is how `wait`, the retry and `fetch_refs` were proven with the lab off.

- **A project's images in the cluster registry**: `make image-mirror` puts an image there, and a
  job's own Docker daemon pulls it through `PRIMARY_FACILITATOR_REGISTRY`. Run for real.
- **Only the stages a commit needs**: the profile's `changed_stages` command names them and
  `run --changed` (or `STAGES="a b"`) runs those. Tested as a plan.
- **One verdict per stage and commit**: a stage that passed for a commit is answered from that
  run and takes no node (`--fresh`, `FRESH=1` or `verdict_reuse = off` to run it again). Tested
  as a plan and proven on a lab. A request while the same stage of the commit is running follows that run, with the same image and stage (`state/going/`; each submission removes the marks of runs that ended); tested against a scripted cluster.
- **A size policy** (`size_policy = speed | throughput`): at `throughput` a run takes its
  smallest size while another run of any project waits for a node. Tested as a plan; in use on
  a lab with two clients.
- **A stage's own time limit** (`stage.<name>.timeout_minutes`), and **what its Docker daemon
  has** told to a job that starts containers (`PRIMARY_FACILITATOR_DOCKER_CPUS`,
  `PRIMARY_FACILITATOR_DOCKER_MEMORY_MB`). Tested as a plan; asked for by the first consumer.
- **A stage cut into shards** (`stage.<name>.shards`) becomes that many jobs, each preferring
  a node the others are not on. The run has one id; `wait`, `logs` and `cancel` on it cover
  every shard, and it passes when all of them pass. Tested as a plan; not yet run by a project.
- **With a private Docker daemon the runner keeps at least 512Mi** of the size: a fifth of a
  small size was not enough to hold the clone.

- **A cache of the public image registry**, optional: `image_cache_port` in the cluster
  configuration makes `cluster-registry` run it on the primary; a job's Docker daemon and each
  node's runtime ask it first and fall back to the public registry. In use on a lab: the nodes'
  runtimes and the jobs' Docker daemons pull the images of a project's stages through it.
- **A primary that changed network says so**: `discover`, the other commands and
  `cluster-status` name the lost address instead of "the cluster does not answer". Met for real.

Still to build: (a) `exclusive` stages; (b) retry of a run lost
with its node; (c) storage limits on a job's inner Docker data; (d) a floor on a node's measured disk for
disk-heavy stages (`docs/findings/a-primary-disk-under-builds.md`). Built: a limit on the runs
with their own Docker daemon a node takes at once (`docker_runs_per_node`, runbook 2).

Done when: an agent session on the primary runs its full gate through `test-run`, the primary's
load stays flat, and two runs execute at once on different nodes. The second half is met. Of
the first: one project's gate set runs on the cluster and holds that project's test lock on
the primary for under a minute where it held it for eight; its suites that start containers
still run on the primary, an hour at a time (`findings/a-consuming-session-observed.md`).

## 7b. Pipelines: a stack divided among nodes — first half written

For a test stack larger than one machine ([finding](findings/pipelines-across-nodes.md)).

| Command | State |
|---|---|
| `make pipeline-plan NAME=…` | written: the dialog that divides the project's services among the nodes |
| `make pipeline-apply NAME=…` | run on a lab: Terraform creates namespace, quota, division, node marks |
| `make pipeline-list`, `pipeline-render`, `pipeline-remove` | written |
| `make pipeline-run NAME=… [REF=…]` | passed on a lab with a demonstration stack of public images, before it became a detached run: one commit's images, stack, test stages, verdict, removal. As a run of the primary that outlives the terminal, with a time limit: tested against a cluster that is a script |
| `make pipeline-request [PROJECT=…] [REF=…]` | written, tested against a cluster that is a script: the queue of a project. A request waits its turn, takes the first free pipeline, joins a run or a request of the same commit; `pipeline-cancel REQUEST=…` takes it out |
| the nodes of a pipeline | written, tested against a cluster that is a script: a run checks its nodes first, closes them to other work with a taint for its length, and its test jobs are selected onto them only; other runs see them as full |
| `make pipeline-status`, `pipeline-wait`, `pipeline-logs`, `pipeline-cancel`, `pipeline-release` | written, tested against a cluster that is a script: the claim on a pipeline (who, which commit, since when, which step), following, stopping and giving back |

Terraform is used for this and nothing else (`terraform/pipeline`); its state is kept under
`config/local/pipelines/`. A stage may be cut into shards (`stage.<name>.shards`), in a
pipeline or not. `primary-facilitator pipeline request | status | wait | cancel` asks from a
project's directory, on the primary or from a client (written, tested as a plan). The services
of a stack receive credentials as two Secrets a run creates and removes (`pipeline.env`,
`pipeline_secret_file.<id>.source`; written, tested as a plan). Still to
build, in this order: a plan that shows how many runners fit, and a check that the nodes have
the room the plan counted on; removing a run's images from the registry. `--json` for the pipeline commands and the kit's
`pipeline` command are built (tested as a plan; no project's stack has run through them yet).

## 7c. Operator machines as clients; a primary that can move — clients proven, moving written

The primary owns the lab; an operator machine (any system with Python 3, git and ssh) is a
client of it. `client-init` on the machine, `client-add` on the primary: a key restricted to
`primary-facilitator serve`. A command on the client pushes its commit to the primary and is
answered there, so the project's helper is unchanged and no code host is involved.
`session-*` keep an agent running in tmux after the operator logs out. `primary-restore` puts a
backup in place on another machine without the old cluster's credentials; the cluster is formed
again there. Procedure: [runbook 8](runbooks/08-operator-machines.md).

A client may have a limit on its runs at once (`client-limit`, or `client_max_runs` for all):
beyond it the answer is "not usable" and the project runs the stage locally. `run --changed`
from a client runs the project's listing there, where the tree is, and asks the primary for the
stages it names (`run --stages`). `client-remove` stops keeping the commits the client sent.
A cluster command (`make test-queue`, …) on a client says that it belongs on the primary.
`tests/client-ssh.sh` runs all of it against a real sshd in a disposable host.

In use on a lab: a macOS and a Linux client (one of them a former node) verify a project's
commits on the cluster through the primary, and `status`, `benchmark` and `client-list` name the
machine each run came from. Open: the limit per
client and moving the primary have not been used for real; the limit is checked when a run is
asked for, so one request for several stages can pass it; `fetch_refs` of a project reaches
only what the client sent.

## 8. Supervisor

The long-running process on the primary that replaces the operator's typing. It is the
dispatcher of `docs/earlier-design/dispatch-model.md` with one change: a slot is an **agent session on the
primary** (its own worktree), not a node — nodes now only verify.

Each round:

```
survey   projects registered and passing project-check; per project: backlog in priority
         order, open pull requests and their check state, what is held          (one read)
measure  free test capacity on the cluster; agent-account limits; open-PR cap
pick     code, not a prompt: land > fix a failing PR > new item; a new item only when its
         declared part of the tree is free and there is capacity to verify it
assign   start or direct an agent session on the primary with exactly those items
collect  structured result per session; verify "idle" against the backlog
report   one status view: sessions, items, runs, what waits on what
```

The bottleneck it manages is verification: it never starts more work than the cluster can
test, and it spends free capacity on the pull requests nearest to landing first.

| Command | Does |
|---|---|
| `supervisor-init` | Add the supervisor's settings to `config/local/cluster.conf` (projects to run, session cap, round interval, account labels). |
| `supervisor-start` · `supervisor-stop` | Run it as a user service on the primary so it survives logout; stop finishes the round in hand. |
| `supervisor-drain` | Finish what is in flight, start nothing new. |
| `supervisor-status` · `supervisor-logs` | The report above; the event log. |
| `supervisor-once` | One round in the foreground, with `DRY_RUN=1` printing the pick without assigning. |

Build order: `supervisor-once DRY_RUN=1` (survey, measure and pick only — useful on its own as a
"what would I do next" view) → assign one session → collect → loop as a service → land.
The supervisor never writes to a backlog itself (hard rule 4).

## 9. Day-two operations

### Growing and shrinking the cluster

The cluster is expected to change size while it is working. Every case is one short sequence,
and none of them stops the supervisor: it re-reads capacity each round.

| Case | Sequence | State |
|---|---|---|
| Add a machine later | `node-add` → `node-enroll NODE=…` → `node-prepare NODE=…` → `node-check NODE=…` → `cluster-join NODE=…`. Other nodes are not contacted. The new capacity is used from the next round. | written (`node-prepare` installs the measuring tools; its firewall part is planned) |
| Take a machine out for a while | `cluster-drain NODE=…`: no new test runs land there, running ones finish (or are moved after `TIMEOUT=`). `cluster-resume NODE=…` brings it back. k3s stays installed. | planned |
| Switch the lab off, or restart it | `node-poweroff` / `node-reboot` (all cluster nodes, or `NODE=…`; the primary is never included). Both refuse while runs execute on a target and take the node out of scheduling first. A reboot waits for the machine to come back and resumes it; after a power-off, `node-resume` once the machines are on again. `node-wake` switches them on with wake-on-LAN, using the hardware address `node-check` recorded, and resumes them. | `node-poweroff` done; `node-wake`, `node-reboot` written, not yet run for real |
| Remove a machine from the cluster | `cluster-leave NODE=…`: drain, delete it from the cluster, uninstall k3s there. The machine stays enrolled and can re-join. | done, for a running machine and one switched off (`FORCE=1`) |
| Remove a machine entirely | `cluster-leave NODE=…` → `node-forget NODE=…`: also removes the fleet key, the sudo rule and whatever `node-prepare` changed. | written (undo of `node-prepare` planned) |
| A machine died or is unreachable | `cluster-leave NODE=… FORCE=1`: delete it from the cluster without contacting it. When it comes back, `cluster-leave` once more cleans it, or `cluster-join` re-adds it. Re-queuing the runs that were on it is not built. | written, tested against a stopped host |
| Replace a machine, same name | `cluster-leave FORCE=1` → `node-forget` → `node-add` with the new address → enrol → join. The old host key is dropped by `node-forget`, so the new one is not mistaken for it. | planned |
| A machine changed address | `node-readdress NODE=… ADDR=…`: update the record, the SSH config and the node's k3s setting, restart its agent. | planned |
| A removed machine must not be able to re-join | `cluster-rotate-token`: issue a new join token and hand it to the remaining nodes. Run after removing a machine you no longer control. | planned |

What must hold, and gets tested with disposable hosts before real ones:

- **A run is never silently lost.** A run on a node that is drained, removed or dead ends as
  finished, moved or `lost` — and `lost` is retried once, then reported.
- **Removal is checked, not assumed**: after `cluster-leave` the command verifies no k3s
  process, service or interface of ours remains, and says so.
- **The last node can be removed.** Runs then stay pending and `test-queue` says why; nothing
  falls back to the primary unless `PRIMARY_SCHEDULABLE=1` was chosen.
- **`cluster-status` shows the difference between the record and the cluster** — done: a
  `machines:` report with one line per machine that is powered off, not answering, out of
  scheduling, not joined or not recorded, and the command that fixes it.

### Other operations

| Command | Does |
|---|---|
| `cluster-upgrade [K3S_VERSION=…]` | **Written.** Server first, then nodes one at a time, each drained and checked Ready at the new version before the next; refuses a downgrade, a skipped minor version, and running runs or kept stacks without `FORCE=1`. |
| `node-reserve NODE=… RESERVE_CPU=… RESERVE_MEM=…` | **Written.** Record what a node keeps back for its other workload; `cluster-join` applies it. |
| `primary-backup TO=…` | **Done.** One private archive of `config/local/` (the fleet key, kubeconfig, profiles, secrets). Losing that folder means re-enrolling every node. |

## Integration track — a package projects discover and use

Design and reasons: `docs/integration.md`. The stages above make a cluster and run jobs for a
project the operator registered by hand. This track turns that into an independent package a
project's own agentic workflow finds and uses without anyone registering anything, and that the
project still works without. **The facilitator provides resources; the project orchestrates.**

| # | Stage | Delivers | State |
|---|---|---|---|
| I1 | Package and entry point | `bin/primary-facilitator` runnable from any directory; `VERSION`; `make primary-install-cli` links it onto `PATH` and writes the well-known endpoint file; `primary-facilitator version`, `primary-facilitator doctor` | done |
| I2 | Machine-readable interface (contract 1) | `--json` for `discover`, `capacity`, `run`, `status`; the exit codes; the JSON shapes written down and held by a test; contract number in every answer | done for `discover`, `capacity`, `run`, `status`, `queue`, `pipeline` and `project audit` from a real project's directory and from clients (`run` gives one final object, not yet an event stream) |
| I3 | The manifest moves into the project | `.primary-facilitator/project.conf` in the project, found from the current directory (worktrees included); local overlay for secrets, quota and decisions; `primary-facilitator project init` writes the template there; before every run the image is checked, and the namespace and source service are re-applied when the profile or the image changed | done: a real project carries its manifest, and a client sends it with each commit (a client's run needs it in the commit); the local overlay keeps what is the operator's |
| I4 | Resource overview for workflows | `primary-facilitator capacity`: nodes, per-stage sizes and fit, runs that fit now, the primary's own free CPU and memory, one line of advice a workflow can act on | written, tested (`runs_now` per stage) |
| I5 | Consumer kit | `consumer/`: a discover-or-fall-back shell helper, a make fragment for the executor switch, a health-check row, an agent instruction file, a graph-node snippet — each copyable on its own and tested against a throwaway project. `primary-facilitator project kit` puts it into a project or updates a copy; `project audit` names what still keeps a project's work off the cluster | done: copied and kept current in a real project |
| I6 | First consumer | In a real project, through that project's own change process: the manifest, the presence row, the executor switch on its verify entry point, size awareness, capacity-aware fan-out. Measured before and after | in use: the manifest, the presence row and the executor switch on the project's verify entry points, and stages for its suites that start containers (with their own Docker daemon), one of them cut into shards; measured (`findings/consumer-adoption.md`, `findings/a-consuming-session-observed.md`). Not yet: sizes taken from measured use (`status --json` gives `used` for that), capacity-aware fan-out, a pipeline of its own stack |
| I7 | Autonomy and safety | Several clients at once (`docs/filling-the-cluster.md`: one verdict per stage and commit and `size_policy` built, the rest of its steps not); fair shares between projects; retry of a run lost with its node; cleanup; `discover` answers "not usable" when nodes are off (done), and optionally wakes them; nothing a consumer can ask for touches another project | partly: one verdict per stage and commit, `size_policy`, "not usable" with nodes off, and the queue in plain words (`queue`) are built |
| I8 | Release | Versioning and a changelog, compatibility rule for the contract number, install and uninstall, the repository made public | partly: `VERSION`, moving with the kit's version, a changelog, `primary-install-cli` and `primary-uninstall-cli`; not public |

Order and what each needs:

1. **I1 → I2 → I4** need nothing from any project and are testable here with a throwaway
   repository. I2 is where the Python command-line interface starts (JSON in shell is the wrong
   tool); the existing shell scripts stay as they are for bootstrap and are called by it.
2. **I3** changes where a profile lives. The current `config/local/projects/<name>.conf` keeps
   working as the local overlay, so nothing registered today breaks.
3. **I5** is written against the test project of I2, then **I6** applies it to a real one.
   I6 is the only stage that changes another repository, and it does so by that repository's rules.
4. **I7 and I8** harden what the first consumer shows is actually used.

Done when: in a project that carries a manifest, on a machine where `primary-facilitator` is installed, an agent
runs the project's ordinary verify command in a worktree and the stage executes on the cluster,
sized by what is free — and on a machine without `primary-facilitator`, the same command runs locally with one
line saying so.

What this changes in the stages above:

- **Stage 8 (supervisor) becomes optional.** A project with its own orchestrator does not need
  one. It stays in the plan for projects that have none, built on the same interface a
  consumer uses rather than on private access.
- **`project-add` and the hand-written profile** become the fallback for a project that carries
  no manifest.
- **The knowledge graph** (`okf/`) is how a consumer's graph refers to this package; the gate
  `make dev-okf` keeps it in step with the tree.

## Decisions

Taken:

| Decision | Outcome |
|---|---|
| Is the facilitator a provider that projects call, or an orchestrator that drives them? | Provider (`docs/integration.md`); an orchestrator stays possible as an optional layer (stage 8) |
| Does a project use an installed facilitator automatically? | It opts in by carrying a manifest (`enabled = 0` opts out); after that every session uses it without being told |
| Language of `primary-facilitator` | Python, standard library only, over the existing shell scripts, which stay for bootstrap |
| How images reach nodes | A plain registry on the primary, not k3s's embedded mirror |
| How an unpushed commit reaches a job | A read-only git service in the project's namespace over the primary's `.git` directory |
| A private Docker daemon in a job | A privileged sidecar, reached over a socket in a shared volume |
| Is the sudo rule installed at enrolment? | Only when asked for (`SUDO_RULE=1`) |
| The earlier design (an agent session on every node) | Set aside: `docs/earlier-design/` |

Open:

| Before | Decision |
|---|---|
| I6 | Which credential inputs of a real project may be loaded into the cluster. The operator's, per file |
| I7 | How shares between several projects are set: a quota per project exists, a fair-share rule does not |
| I8 | The commit history that is published, and the exact legal name in `NOTICE` |
| 9 | Whether the primary stays the k3s server, given that its disk and its sleep state can take the registry down |
