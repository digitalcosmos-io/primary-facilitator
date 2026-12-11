# The project contract

What a project must provide so that the facilitator can run it across a fleet. Draft. Items are
grouped by what each one makes possible.

## Required

1. **Cross-machine claiming**. The backlog lives where every node can reach it
   (typically the code host), and a claim is visible to other nodes before work starts.
   Coordination through a shared filesystem or a host-local lock only protects one host.
2. **A loop prompt**. One instruction that makes the agent do a bounded unit of
   backlog work, safe to repeat, and that returns cleanly when there is nothing to do.
3. **A health check**. A command that exits non-zero when a tool, sign-in or setting is
   missing on this machine, and says which.
4. **Agent permissions suitable for unattended use**. The project decides the
   permission mode and guardrails.
5. **Non-interactive setup**. Preparing a fresh checkout must not need a terminal.

## Needed for organised delegation

- **A way to restrict what a session takes** — a lane: by area, label, zone or an explicit list
  of items. Ideally an argument to the loop prompt or a file the loop reads.
- **A directed-work prompt** — "work on exactly these items", with a cap on how many are in
  flight at once, and a switch that stops it short of merging.
- **A structured result** from that prompt (`docs/earlier-design/dispatch-model.md` → "What a node is asked to
  do"): what advanced, what is ready, what stopped or is blocked and why, what timed out.
- **Per-item declarations** the pick can read without a model: which parts of the tree an item
  writes (so two can run side by side), and optionally the model and effort to work it at.
- **A machine-readable map of what is held** right now, by claims and open pull requests.
- **Stages that can be run separately**, so a serial stage (merging) can be held by one node
  while others stop short of it.
- **Machine-readable backlog listing** — item, stage, claim holder, holder's host, claim age.
- **A drain signal** — a way to tell a session to finish the unit in hand and take nothing new.

Where a project lacks one of these, the facilitator falls back to typing instructions into the
session, which works but is not enforced.

## Needed for verification on a cluster

A project built to be tested on one machine usually carries that machine's size in its files.
See `docs/findings/stack-sizing.md`.

- **Stages**: the commands that verify a commit in a fresh clone, each runnable on its own.
- **Sizes that follow one input.** The limits of the project's local services and the worker
  counts of its test runners derive from a size name or from the budget variables below, with
  today's values as the default. CPU and memory move together; the project owns the ratio.
- **A test composition of the local stack**: only what a stage needs, started without a terminal.
- **Per stage, the sizes it can run at** (profile: `stage.<name>.size.<label>.…`), smallest
  first; the facilitator picks by what is free.
- **A listing of what a commit touches**, as stage names: the profile's `changed_stages`
  command. `primary-facilitator run --changed` then runs only those.

## Needed for a stack divided among machines

Only for a project whose test stack does not fit on one machine
([finding](findings/pipelines-across-nodes.md), [runbook 7](runbooks/07-pipelines.md)).

- **The test stack as cluster manifests**: a directory with a `kustomization.yaml`
  (`pipeline_stack`), one Deployment or StatefulSet per service. The facilitator does not
  translate Compose files.
- **Each service's needs**: `service.<name>.cpus` and `.memory`, named like its workload, and
  `service.<name>.with` where two must share a node.
- **Images that hold the commit's code**, since a cluster has no shared checkout to mount.

- **For a run**: `pipeline_build` (builds and pushes the commit's images), `pipeline_image.<key>`
  (the image names its manifests use), `pipeline_stages` (the stages that test against the
  stack). A stage reads `PRIMARY_FACILITATOR_PIPELINE_NAMESPACE` to find the services, and
  `PRIMARY_FACILITATOR_SHARD` / `PRIMARY_FACILITATOR_SHARDS` when it is cut into shards.
- **Limits of a run**: `pipeline_ready_minutes` (how long the stack may take to become ready,
  default 10) and `pipeline_run_minutes` (how long the whole run may take, build and stages
  included, default 120). A run past the second is stopped and the pipeline given back.
- **What a run ends with**: the stages' own exit code; 96 when the stack could not be built,
  applied or made ready; 93 when the run passed its time limit; 130 when it was cancelled.

The division among nodes is not the project's: the operator makes it per lab.

## Being a consumer of an installed facilitator

How a project finds the facilitator, what it may call and what it adds to its own tree (a
manifest, a presence check, an executor switch, a graph node) is `docs/integration.md`. A
project must keep working, unchanged, where no facilitator is installed.

## Recommended

- Use the node / runner identity in claims so a dead holder can be identified.
- Report capabilities from the health check per project area ("this machine can verify X"),
  so lanes can be derived instead of discovered by failure.
- Declare the toolchain and the gitignored inputs the gates need.
- Make the local service stack relocatable (no fixed container names or host ports).
- Declare resource needs of a full verification run.
- Tolerate a fresh clone: no dependence on sibling directories outside the checkout.

## Environment the facilitator provides to a job

What a stage's command finds in its job. (A session the facilitator starts, `make session-*`, is
given none of these; `PRIMARY_FACILITATOR_LANE` and `_ROLES`, for sessions of the supervisor, are
planned.)

| Variable | Meaning |
|---|---|
| `PRIMARY_FACILITATOR_NODE` | name of the node in the inventory |
| `PRIMARY_FACILITATOR_RUNNER_ID` | the run's id (a shard's: `<id>-s<n>`) |
| `PRIMARY_FACILITATOR_PROJECT` | profile name |
| `PRIMARY_FACILITATOR_STAGE`, `PRIMARY_FACILITATOR_REF` | the stage, and the commit under test (40 hex) |
| `PRIMARY_FACILITATOR_REPOSITORY`, `PRIMARY_FACILITATOR_FETCH_DEPTH`, `PRIMARY_FACILITATOR_FETCH_REFS` | where the runner fetched the commit from and how (the stage finds it checked out; read, not needed) |
| `PRIMARY_FACILITATOR_COMMAND` | the stage's command, as the manifest gives it |
| `PRIMARY_FACILITATOR_SECRET_FILES` | the secret files placed in the checkout for this stage (`secret_file.*` of the local overlay), as `<id>=<path>` |
| `DOCKER_HOST` | in a job of a stage with `inner_docker = 1`: the socket of its own Docker daemon |
| `PRIMARY_FACILITATOR_SIZE` | the size label chosen for this run (`small`, `large`, … as the profile names them) |
| `PRIMARY_FACILITATOR_CPUS` | CPUs this run may plan for (whole number, rounded down) |
| `PRIMARY_FACILITATOR_MEMORY_MB` | memory it may plan for |
| `PRIMARY_FACILITATOR_DOCKER_CPUS`, `PRIMARY_FACILITATOR_DOCKER_MEMORY_MB` | in a job of a stage with `inner_docker = 1`: the share of the size its own Docker daemon has, which is what the containers the stage starts may use between them. The CPUs may carry a decimal (`3.2`) |
| (a path named in `stage.<name>.cache`) | in a job: a directory kept on the node between runs of that stage, per project and stage; empty on a node the stage has not run on |
| `PRIMARY_FACILITATOR_IMAGE` | in a job: the image it runs in, `<path>:<tag>` |
| `PRIMARY_FACILITATOR_REGISTRY` | in a job: the address of the cluster registry, for the job's own Docker daemon to pull images the project mirrored there |
| `PRIMARY_FACILITATOR_SHARD`, `PRIMARY_FACILITATOR_SHARDS` | in a job: which part of a stage cut into shards this job is, and of how many (1 and 1 otherwise) |
| `PRIMARY_FACILITATOR_PIPELINE`, `PRIMARY_FACILITATOR_PIPELINE_NAMESPACE` | in a job of a pipeline run: the pipeline, and the namespace its services are in (`<service>.<namespace>`) |

What else a job's environment holds, and does not:

- **Git identity**: `primary-facilitator job <job@primary-facilitator.invalid>`, in the user's git
  configuration of the job, so that a stage which commits (a merge, a fixture) can. It is not
  exported as `GIT_AUTHOR_*` or `GIT_COMMITTER_*` (unless the job has no writable home for that
  configuration): a repository's own configuration, or `git -c user.email=…`, wins over it. A profile that needs another identity sets those
  variables itself. There is no code-host sign-in in a job unless the project provides a token.
- **Locale**: none is set (`LANG` and `LC_*` are unset, so tools behave as in `C`). The image
  has `C`, `C.utf8` and `POSIX`. A stage that sorts or compares text and needs another locale
  sets it in its own command.
- **The image**: `PRIMARY_FACILITATOR_IMAGE` names the image the job runs in; it is also the
  second line of the job's log and a column of `primary-facilitator status`. The tag is a hash
  of everything the image is built from (base, packages, the setup script, the job script), so
  a changed profile gives a new tag, built before the run, and an unchanged one is reused.
- **The first fetch may be refused** for a few seconds while the cluster admits a new pod to
  the source; the job tries again and logs why the first attempt failed.

The names are fixed (`docs/integration.md` → "Names"). `PRIMARY_FACILITATOR_SIZE`, `_CPUS` and
`_MEMORY_MB` are what a stage's command reads to choose its worker count.
