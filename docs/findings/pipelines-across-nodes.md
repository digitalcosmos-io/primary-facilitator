# Finding: a test stack too large for one machine, and the pipeline that divides it

**Status: read from one real project's Compose files; built; a whole run passed on a lab with a
demonstration stack of public images. A stack of a project's own images has not run. The claim
on a pipeline and the run owned by the primary are tested against a cluster that is a script,
not yet on a lab.** Why "one stage, one pod, one node"
stops being enough, what a pipeline is, and what is the tool's and what is the project's.

## What was found

- **A development stack can be larger than any one machine in the lab.** Read from one project:
  the memory limits of the services that start by default added up to more than the memory of
  the largest machine, and the CPU limits to twice its cores. Run on one host, it swaps.
- **About half of that was development tooling**: hot-reload servers, a component browser, admin
  pages, a documentation server. A test run needs the built application behind a web server.
- **Almost every service mounted source from the checkout.** On a cluster there is no shared
  checkout: a service gets the commit's code as an image built for that commit, or fetches it
  at start.
- **The machines of a lab are unequal.** A division that suits one lab is wrong for the next.
- **The pressure is on one commit at a time.** A queue of pull requests waiting for a verdict
  costs more in conflicts than the verification costs in machines; the cluster should make one
  verification as fast as it can before it makes several at once.

## What the job model cannot do

A job is one pod on one node, with its stack inside a private Docker daemon. That gives many
runs side by side and never more than one machine to any of them. A stack that needs more than
one machine cannot run as a job at all.

## A pipeline

A **pipeline** is a standing place for one project's test stack, spread over nodes:

| Part | What it is | Who creates it |
|---|---|---|
| Namespace, quota | `primary-facilitator-<project>-<pipeline>`, with a quota on requests equal to the capacity of its nodes | Terraform, `make pipeline-apply` |
| Nodes | Each test node belongs to at most one pipeline; a mark on the node says which | Terraform |
| Division | Which service runs on which node | The operator, in `make pipeline-plan`; stored by Terraform in the namespace |
| The stack of one commit | The project's services, as cluster workloads, each on its node with the size the plan counted with | A run (to build), from the stack the project ships and the overlay of `make pipeline-render` |
| Test runners | Pods that run the suites against the stack, on whatever the services left free | A run (to build) |

One pipeline serves one commit at a time. A second pipeline needs nodes of its own, so a lab
that grows gets `pipeline-2`; until then the remaining capacity stays with the jobs.

## The division is a dialog

The tool cannot know a lab, and the project cannot know it either. So:

- **The project declares** each service of its test stack and what it needs:
  `service.<name>.cpus`, `service.<name>.memory`, and `service.<name>.with` for a service that
  must share a node with another (a cache beside the process that uses it).
- **The tool proposes** a division: the largest service first, each on the node that keeps the
  most memory free afterwards. The load ends up level across unequal machines and no node is
  filled to the point where it swaps.
- **The operator moves** what they know better (`m <service> <node>`) and accepts. A move that
  does not fit is refused with the numbers. A service that fits nowhere stops the plan: make it
  smaller, or add a machine.
- **The result is a file** under `config/local/pipelines/`, readable and editable, kept when the
  plan is run again.

## Unequal machines, measured

Core counts and memory say how much a machine holds, not how fast it is. `make node-benchmark`
measures each machine with common tools (one core and all cores, memory throughput, small
synchronous writes, network to the primary) and records the result. Capacity stays the hard
limit; the measurement ranks the machines a service fits on, and only for a service that says
what it is hungry for (`prefers = cpu | disk`). Seen on the first lab: an older machine with the
most cores and memory was the slowest per core by a factor of three and the fastest at
synchronous writes by a factor of four, so "the biggest machine" is the wrong rule for both.
Numbers taken on a busy or swapping machine undersell it, and the command says so.

## Why Terraform, and only here

The standing part of a pipeline is declarative state that should be created, compared and
removed as a whole: Terraform does that and shows the difference before it acts. It is kept to
this one module (`terraform/pipeline`), with its state beside the rest of the local
configuration. Forming the cluster stays with the scripts: it is a sequence of steps over SSH
with sudo, which a state file does not describe. The stack of one commit is not Terraform's
either: it lives for one run.

## What is the project's (hard rule 3)

- The test stack **as cluster manifests**, in a directory with a `kustomization.yaml`, named by
  `pipeline_stack` in the profile. A project that already deploys to a cluster has most of it.
  This tool does not translate Compose files: bind mounts and profiles have no faithful
  translation.
- One workload (Deployment or StatefulSet) per declared service, with the same name.
- Images that hold the commit's code.
- What a test runner runs, and how it is cut into shards.

## Costs to expect

- Images are built for every commit before anything starts.
- A service on another machine answers over the network: slower per call than on one host.
- A fresh stack per commit pays its start-up every time; a stack that stays would be faster and
  would let one run's leftovers fail the next. Fresh is the decision.

## One commit through a pipeline

`make pipeline-run NAME=<pipeline> [REF=…]`, on the primary:

1. **Takes the pipeline.** One commit at a time, by a claim made in one step: who asked, which
   commit, since when, at which step. A second run is refused and told all of that. The run
   itself belongs to the primary: it is started detached, its log and verdict are kept, and it
   has a time limit as a whole (`pipeline_run_minutes`). `pipeline-status`, `pipeline-wait`,
   `pipeline-logs`, `pipeline-cancel` and `pipeline-release` are how it is watched and stopped.
   Before it starts anything it removes what an earlier run left in the namespace.
2. **Builds the images**, if the profile has `pipeline_build`: the project's own command, in a
   clean checkout of the commit, told where to push and under which tag.
3. **Starts the stack**: the manifests *of that commit*, through the overlay, into the
   pipeline's namespace; every image the profile names comes from the cluster registry at the
   commit's tag. Waits for each service to be ready and says on which node it is.
4. **Runs the test stages** the profile names (`pipeline_stages`) as ordinary jobs at the landing
   priority, on whatever the services left free. A job reaches a service as
   `<service>.$PRIMARY_FACILITATOR_PIPELINE_NAMESPACE`. A stage with `shards = N` runs as N jobs
   side by side, each told its number.
5. **One verdict**: the exit code of the stages. A stack that cannot be built, applied or made
   ready is exit 96 (could not prepare), never a test failure.
6. **Removes the stack**, whatever happened, including after a cancel or the time limit, whose
   test jobs go too. `KEEP=1` leaves it up to look at and the pipeline taken until
   `pipeline-release`.

The test jobs are the jobs that already exist, so sizes, logs, the retry after running out of
memory and the reserved exit codes are the same.

## Built

`make pipeline-plan`, `pipeline-apply`, `pipeline-list`, `pipeline-render`, `pipeline-run`,
`pipeline-remove`; the Terraform module; shards for any stage; `tests/pipeline.sh`, which runs
the dialog against made-up unequal nodes, builds generated overlays with kustomize, and checks
a run as a plan.

## Open

- **Run once on a lab of three machines, with a two-service stack of public images**: the
  dialog on the real nodes, `pipeline-apply` (six resources), the stack started with each
  service on the node of the division, three shards on three machines, the stack removed. The
  shards themselves failed with exit 90 for a reason outside pipelines (the primary had lost
  its routes on the cluster's network after its interface went down; runbook 6). A later run
  of the demonstration stack passed. A stack built from a project's own images is still
  unproven.
- A node that is off or held back is not offered to the dialog (met on that run).
- **Secrets for the stack**: a run creates two Secrets in the pipeline's namespace before the
  stack, from `config/local/secrets/<project>/pipeline.env` and the files the profile names
  (`pipeline_secret_file.<id>.source`), labelled with the run and removed with it; the project's
  manifests name them. Tested against a cluster that is a script; no real service has started
  with one yet. Not in it: a secret per service (every service of the stack may name both), and
  rotation.
- **Asked for through the command** (`primary-facilitator pipeline request | status | wait |
  cancel`), on the primary or from an operator machine that is a client; a client's commit that
  names a `pipeline_build` needs the operator's word, since that command runs on the primary.
  Tested with the SSH connection replaced, as a plan; a whole run asked for by a client has
  not been made. Each takes `--json`; the consumer kit's helper asks through
  `primary-facilitator.sh pipeline -- <local command>` and falls back locally (tested with a
  stub, not yet from a project).
- **A queue per project** (`make pipeline-request`): a request names a commit, waits its turn
  first come first served, takes the first free pipeline of the project, and joins a run or a
  request of the same commit. Tested against a cluster that is a script. Not in it: priorities
  between requests, a share per operator, dropping a request a newer commit made pointless
  (that is the project's to decide), and requests surviving a restart of the primary.
- **The nodes of a pipeline belong to its run**: a run's test jobs are selected onto the marked
  nodes only; for the length of a run the nodes carry a taint that only that run's stack and
  jobs are let past; other runs see them as full. Between runs they are ordinary test nodes.
  The quota of the pipeline's namespace still covers the stack only: the jobs are bounded by
  the nodes they are confined to. Tested against a cluster that is a script: the taint and the
  selector have not been seen to hold on a real scheduler. A workload of the stack that the
  profile does not declare as a service is neither pinned nor let past the taint; a workload's
  own tolerations are replaced by the pipeline's.
- The division levels memory across the nodes; it does not show how many test runners of each
  stage size the remainder holds, and it counts what a node offers, not what is free.
- A run checks that the nodes of the division are up and marked before it builds anything. It
  does not check that they have the room the plan counted on (work that was already running
  there stays).
- The images a run pushes at the commit's tag are never removed from the registry.
- The claim, the detached run, cancel, the kept stack and the time limit are tested against a
  cluster that is a script (`tests/pipeline.sh`); none of it has run on a lab.
- Only the first container of a workload is given the service's size.
- Numbers: how long image builds and stack start-up take against the time the suites save.
- Whether a node may be shared between a pipeline and ordinary jobs when the pipeline is idle.
