# Implementation plan — from empty lab to supervised test cluster

The order in which the pieces get built, what each stage changes and where, and how to tell it
is done. Stages are small enough to run, test on one machine and commit separately.
Shape and reasons: `docs/cluster-bootstrap.md`, `docs/findings/pipeline-runner-models.md`,
`docs/dispatch-model.md`.

State: **done** = run for real · **written** = code exists, dry-run only · **planned** = no code.

| # | Stage | Make group | State |
|---|---|---|---|
| 0 | Initialise the primary | `primary-*` | done (`primary-install` planned) |
| 1 | Add and enrol machines | `node-*` | done |
| 2 | Prepare machines | `node-*` | planned |
| 3 | Form the cluster | `cluster-*` | done (`leave`, `destroy` written) |
| 4 | Cluster services | `cluster-*` | planned |
| 5 | Register a project | `project-*` | planned |
| 6 | Runner image | `image-*` | planned |
| 7 | Tests as jobs | `test-*` | planned |
| 8 | Supervisor | `supervisor-*` | planned |
| 9 | Day-two operations | `cluster-*`, `node-*` | planned |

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

Not done here: disabling swap, changing Docker, kernel upgrades. If k3s needs one of them on a
given host, `node-check` says so and the operator decides.

Done when: a node that failed `node-check` passes after `node-prepare`, and `node-forget` on a
prepared node leaves no file or firewall rule behind.

## 3. Form the cluster — done; removal not yet run for real

`cluster-init`, `cluster-join`, `cluster-status`, `cluster-leave`, `cluster-destroy`.

Result of the first real run: `docs/findings/k3s-beside-docker.md`. Steps 3 and the
Compose part of step 2 are still open. The order that was followed, on the primary plus **one** node:
1. `cluster-init`, `cluster-join NODE=…`, `cluster-status`.
2. On the node, with its usual Docker workload running: do existing containers still reach the
   network, are published ports still served, what does idle k3s cost in memory.
3. `cluster-leave`, then compare the node with its state before (packages, firewall rules,
   interfaces, files under `/etc`, `/var/lib/rancher`).
4. Write `docs/findings/k3s-beside-docker.md`; only then join the rest.

## 4. Cluster services

What every project's jobs rely on. Installed as manifests under `runners/k8s/base/`, all labelled
`primary-facilitator/…`, applied by one command.

| Command | Does |
|---|---|
| `cluster-services` | Apply: a namespace for the facilitator; priority classes (`land` > `fix` > `new`, so a merge-blocking run is scheduled before a speculative one); a default limit so a job without requests cannot be created; automatic removal of finished jobs after a set time. |
| `cluster-registry` | Make images built on the primary pullable by every node. First choice: k3s's embedded registry mirror plus importing the image on the primary; fallback: a small registry on the primary bound to the LAN address, with the nodes' mirror setting pointing at it. |
| `cluster-cache` | Optional, later: a per-node cache directory mounted into jobs for dependency downloads. A job must pass without it. |

Done when: an image built on the primary starts as a pod on a lab node without leaving the LAN.

## 5. Register a project

| Command | Does |
|---|---|
| `project-add NAME=…` | Create `config/local/<name>.yaml` from the example. |
| `project-check PROJECT=…` | Walk `docs/project-contract.md` against the project's checkout on the primary: which required and recommended items it provides, which it lacks. This is the "is it prepared for agentic workflows" answer, per project, as a table. |
| `project-sync PROJECT=…` | Create the project's namespace and quota on the cluster; load the secret files and tokens the profile names from `config/local/secrets/<name>/` into cluster secrets. Values never pass through arguments or logs. |

New profile section (provisional), so the pipeline stays the project's (hard rule 3):

```yaml
pipeline:
  source: pushed-ref            # or: primary (unpushed commits served from the primary)
  stages:
    - name: unit
      command: "make test-unit"
      resources: {cpus: 2, memory: 4g}
    - name: integration
      command: "make test-integration"
      needs: [unit]
      resources: {cpus: 4, memory: 12g}
      inner_docker: true        # the stage starts containers
      node_labels: {}           # e.g. a capability only some nodes have
  exclusive: []                 # stage names that must never run twice at once
  timeout_minutes: 60
```

## 6. Runner image

| Command | Does |
|---|---|
| `image-build PROJECT=…` | Build the job image: a pinned base, `git`, the profile's `toolchain`, optionally a project-provided fragment. No credentials, no source code. Tagged by a hash of its inputs, so an unchanged profile rebuilds nothing. |
| `image-push PROJECT=…` | Make it available to the nodes (stage 4). |
| `image-list` | Images built here and which nodes hold them. |

## 7. Tests as jobs

One run = one commit × one stage = one pod, deleted afterwards. Files under `runners/k8s/job/`;
the client is `scripts/test.sh` (later the Python CLI in `control/`).

| Command | Does |
|---|---|
| `test-run PROJECT=… REF=<commit> [STAGE=…] [PRIORITY=…]` | Create the jobs for the stages (in `needs` order), wait, stream the log, exit with the verdict. This is the one command an agent calls instead of running the gate locally. |
| `test-status [RUN=…]` | Runs with stage, node, state, duration; for a pending one, the scheduler's reason. |
| `test-logs RUN=…` · `test-cancel RUN=…` | As named. |
| `test-queue` | Per node: allocatable, requested, free; what is pending and what it waits for. |

Build order inside the stage: (a) one hand-written job running one stage of a real project, to
measure memory and time — the finding everything else is sized by; (b) `test-run` for a pushed
commit; (c) inner Docker for stages that start containers; (d) unpushed commits from the
primary; (e) `needs`, priorities, `exclusive`.

Done when: an agent session on the primary runs its full gate through `test-run`, the primary's
load stays flat, and two runs execute at once on different nodes.

## 8. Supervisor

The long-running process on the primary that replaces the operator's typing. It is the
dispatcher of `docs/dispatch-model.md` with one change: a slot is an **agent session on the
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
| Add a machine later | `node-add` → `node-enroll NODE=…` → `node-prepare NODE=…` → `node-check NODE=…` → `cluster-join NODE=…`. Other nodes are not contacted. The new capacity is used from the next round. | written (`node-prepare` planned) |
| Take a machine out for a while | `cluster-drain NODE=…`: no new test runs land there, running ones finish (or are moved after `TIMEOUT=`). `cluster-resume NODE=…` brings it back. k3s stays installed. | planned |
| Remove a machine from the cluster | `cluster-leave NODE=…`: drain, delete it from the cluster, uninstall k3s there. The machine stays enrolled and can re-join. | written |
| Remove a machine entirely | `cluster-leave NODE=…` → `node-forget NODE=…`: also removes the fleet key, the sudo rule and whatever `node-prepare` changed. | written (undo of `node-prepare` planned) |
| A machine died or is unreachable | `cluster-leave NODE=… FORCE=1`: delete it from the cluster without contacting it; runs that were on it are reported as lost and re-queued. When it comes back, `cluster-leave` once more cleans it, or `cluster-join` re-adds it. | planned |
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
- **`cluster-status` shows the difference between the record and the cluster**: recorded but
  not joined, joined but not recorded, joined but not Ready.

### Other operations

| Command | Does |
|---|---|
| `cluster-upgrade [K3S_VERSION=…]` | Server first, then nodes one at a time, each drained and checked before the next. |
| `node-reserve NODE=… CPU=… MEM=…` | Change what a node keeps back for its other workload. |
| `primary-backup` | Archive `config/local/` (the fleet key, kubeconfig, profiles) to a path the operator names. Losing it means re-enrolling every node. |

## Decisions needed before the stage that depends on them

| Before | Decision | Leaning |
|---|---|---|
| 3 | Is the primary the k3s server, given it may sleep or reboot? | Yes for now; `primary-check` warns when sleep is enabled |
| 4 | How images reach nodes | Embedded mirror first, measured; registry on the primary as fallback |
| 7 | How an unpushed commit reaches a job | Pushed refs first (simplest, already how pull requests work), primary-served later |
| 7 | Inner Docker in a job pod | Privileged inner daemon on dedicated lab machines |
| 8 | Does "all agent sessions on the primary" replace roadmap phase 1 (a session on every node)? | Yes; phase 1's inventory, lanes and roles carry over, its tmux-on-node transport does not |
| 8 | Supervisor language | Python, standard library only, as already decided for `control/`; shell stays for bootstrap |
