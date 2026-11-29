# Finding: how hosted pipelines run jobs on your own machines

**Status: desk research, nothing measured.** Written from the public behaviour of the two common
code hosts' pipeline systems, to decide what the test cluster copies. Version-specific details
must be re-checked against current documentation before anything is built on them.

## Question

Verification (the project's test gates) is the bottleneck of agentic delivery. Hosted pipeline
systems already solve "run this commit's tests somewhere else, in a clean environment, as many
at once as capacity allows". How do they do it when the processors and memory are your own
machines rather than the provider's, and what should the facilitator reuse?

## The shared model

Both systems have the same four parts:

| Part | What it is |
|---|---|
| **Pipeline definition** | A file in the project: jobs, each with a script, an image, auxiliary services (a database, an inner Docker daemon), and ordering between jobs (stages or an explicit dependency graph). |
| **Coordinator** | The code host. Turns an event on a commit into queued jobs, holds the queue, stores logs and artifacts, publishes a status on the commit. |
| **Runner** | An agent on your machine. It **pulls**: it opens an outbound connection, asks for a job matching its labels, runs it, streams the log back. No inbound access to the machine is needed. |
| **Executor** | How the runner isolates one job: directly in a shell on the host, in a fresh container, or as a fresh pod in a Kubernetes cluster. |

Properties both share:

- **A job is self-contained**: a commit id, a script, an environment. It never depends on what a
  previous job left on the machine, so any free runner can take it.
- **Matching is by label.** A job names what it needs (`runs-on` labels in one system, `tags` in
  the other); only runners carrying those labels are offered it.
- **Ordering is declared** (`needs`, stages); **mutual exclusion is declared** (a concurrency
  group / resource group serialises jobs that must not overlap, e.g. a deployment).
- **The result is a status on the commit**, plus logs and artifacts. Merge rules read the status.
- **Caches are an optimisation the job must survive without** (dependency caches keyed by a
  lockfile hash, restored from shared storage).

## Where they differ, on your own machines

| | Runner as a host service | Runner on Kubernetes |
|---|---|---|
| Unit | One long-lived runner process per machine | A controller in the cluster; **one short-lived pod per job** |
| Capacity | A fixed number per runner (one job at a time, or a configured `concurrent` count). The runner does not look at free memory. | Each job pod carries CPU and memory **requests**; the scheduler places it where it fits and leaves the rest pending. Capacity is the cluster's, measured. |
| Isolation | Shell executor: none, leftovers accumulate. Container executor: fresh container per job. | Fresh pod per job; deleted afterwards. |
| Services | Sibling containers on the host's Docker daemon | Extra containers in the job's pod |
| Jobs that need Docker | The host socket (shared, not isolated) or a privileged inner daemon | A privileged inner-daemon container in the pod, or a rootless builder |
| Scaling | Add a machine, register a runner | Add a node; the controller scales runner pods between a minimum and a maximum by queue length |

The host-service form is what the lab does today in spirit: every machine runs its own stack,
serialised by a host-wide lock, unaware of the others. The Kubernetes form is the one that
answers "run as many test stacks as processors and memory allow".

## What the facilitator takes from this

1. **A test run is a job: commit + stage + environment.** Not "the checkout on machine X".
2. **One pod per job, deleted afterwards**, with its services (and, where the project's gates
   start containers, a private inner Docker daemon) inside the pod. This is also what removes
   the fixed container names, fixed ports and host-wide lock listed in `docs/earlier-design/manual-baseline.md`.
3. **Resource requests per job, taken from the project profile** (`resources:`). The scheduler
   then gives the concurrency for free and queues what does not fit. No slot counting by hand.
4. **Labels for capability matching.** Node labels play the role of `runs-on` / `tags`; they are
   the `capabilities` of the inventory.
5. **Stages and their order come from the project** (hard rule 3). The profile names the stages
   and the command for each; the facilitator never invents a pipeline.
6. **Serial stages stay serial** through a named exclusion group — the merger role already is one.
7. **Pull, not push, between job and result**: whoever asked for the run waits on the job's
   status and reads its log; nodes still never talk to each other.

## What it does not take

- **The provider's processors.** Out of scope by decision: the lab is the capacity.
- **A hosted coordinator as a hard dependency.** See the open decision below.
- **Shared caches as a requirement.** A registry mirror and a dependency cache on the cluster are
  later optimisations; a job must pass on a cold node.

## Open

- **Who is the coordinator.** (a) The facilitator creates the jobs itself on the cluster: works
  for commits that are not pushed yet, spends no code-host quota, needs its own small queue and
  status reporting. (b) Install the code host's own runner controller on the same cluster and
  keep the project's native pipeline files: no engine to write, but only pushed commits can be
  tested and the code host stays in the path. They can coexist on one cluster. Leaning (a) for
  the gates an agent runs before opening a pull request, (b) optional for checks on pull requests.
- **How an unpushed commit reaches a job pod**: push to the code host first, or serve the
  primary's repositories to the cluster (a read-only git endpoint, or a bundle per job).
- **Inner Docker in a pod**: privileged inner daemon vs. rootless vs. translating the project's
  Compose stack into pod containers. Same question as roadmap decision "Inner Docker".
- **Memory of one full verification run**, per project — the number that sets real concurrency.
