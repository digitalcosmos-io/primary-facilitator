# Runbook 7 — Divide a test stack among the machines (pipelines)

**State: written, partly proven.** Planning, applying, starting a stack on its nodes and
removing it have run on a lab; a run with a passing verdict has not yet. Reasons:
[the finding](../findings/pipelines-across-nodes.md).

Use this when a project's test stack needs more CPU or memory than one machine has. A
**pipeline** spreads the stack's services over the nodes; one pipeline tests one commit at a
time. For stages that fit on one machine, runbook 3 is enough.

## Before you start

- The cluster is formed and its test nodes are `Ready` (`make cluster-status`).
- `terraform` is installed on the primary.
- The project's profile declares its services and names its stack:

```
pipeline_stack = deploy/test-stack
service.database.cpus = 2
service.database.memory = 4Gi
service.api.cpus = 2
service.api.memory = 2Gi
service.cache.cpus = 500m
service.cache.memory = 512Mi
service.cache.with = api
```

`pipeline_stack` is a directory in the project with a `kustomization.yaml` and one Deployment or
StatefulSet per service, named like the service. `with` keeps a service on the node of another.

## Steps

| # | Run | You should see |
|---|---|---|
| 1 | `make pipeline-plan NAME=pipeline-1` | A table: each node, what it would carry, what is left. Then a prompt |
| 2 | At the prompt: `m <service> <node>` to move, `p` to propose again, `a` to accept, `q` to leave | After `a`: `saved …/pipelines/pipeline-1.conf` |
| 3 | `make pipeline-list` | The pipeline, its nodes, `APPLIED no`, which service is on which node |
| 4 | `make pipeline-apply NAME=pipeline-1 DRY_RUN=1` | The Terraform command and the namespace it would create |
| 5 | `make pipeline-apply NAME=pipeline-1` | Terraform's own summary, then `pipeline-1 is in place` |
| 6 | `make pipeline-render NAME=pipeline-1` | The path of an overlay; `kubectl kustomize <path>` shows the stack pinned and sized |

Useful variations:

- `NODES="lab-host-a lab-host-b"` in step 1 gives the pipeline only those nodes.
- `ACCEPT=1` in step 1 takes the proposal without the dialog (for a script).
- Running step 1 again starts from the division you accepted before.
- The file `config/local/pipelines/<name>.conf` can be edited by hand; apply again afterwards.

## Run one commit through it

Add to the profile what a run needs:

```
pipeline_build = make test-stack-images
pipeline_image.api = example-project/api
pipeline_stages = integration
stage.integration.shards = 4
```

- `pipeline_build` runs on the primary in a clean checkout of the commit. It must build and push
  `$PRIMARY_FACILITATOR_IMAGE_REPOSITORY/<key>:$PRIMARY_FACILITATOR_IMAGE_TAG` for each
  `pipeline_image.<key>`. Leave it out when the stack uses only public images.
- `pipeline_stages` are ordinary stages. Inside a job the stack is reached as
  `<service>.$PRIMARY_FACILITATOR_PIPELINE_NAMESPACE`; a stage with shards reads
  `PRIMARY_FACILITATOR_SHARD` and `PRIMARY_FACILITATOR_SHARDS` to take its part.

| # | Run | You should see |
|---|---|---|
| 1 | `make pipeline-run NAME=pipeline-1 DRY_RUN=1` | The plan: build, apply, wait, each test job with its shard, removal |
| 2 | `make pipeline-run NAME=pipeline-1` | `building the images`, `<service> ready on <node>` per service, `the stack is up`, each job's log, `PASSED` or `FAILED`, `removing the stack` |

`REF=<commit>` tests another commit than the checkout's `HEAD`. `KEEP=1` leaves the stack up
after the run. The exit code is the stages' verdict; **96** means the stack could not be built,
applied or made ready, which is not a test failure.

## Let measured speed steer the proposal

Machines differ in more than core count. `make node-benchmark` (runbook 2) records each
machine's speed per core and its disk speed; the table of the dialog then shows them as
`[core …, disk …]`. A service whose profile says `service.<name>.prefers = disk` (a database) or
`= cpu` is proposed for the node measured fastest at that, among the nodes it fits on. Without a
measurement or a preference the proposal is as before. You can still move anything.

## Reading the table

```
NODE              CPU used/all    MEMORY used/all                 LEFT  SERVICES
lab-host-a             2.5/4.0        2.5/7.8 Gi     1.5 CPU 5.3 Gi  api cache
lab-host-b             3.0/8.0      10.0/15.6 Gi     5.0 CPU 5.6 Gi  database web
left for test runners: 8.5 CPU, 14.8 Gi across 3 node(s)
```

"All" is what the node offers to pods after its reserve. "Left" is what the test runners get:
keep enough of it, the suites are what you are speeding up.

## A second pipeline

A node belongs to one pipeline. After adding machines (runbook 2), `make pipeline-plan
NAME=pipeline-2` is offered only the nodes no pipeline holds. To give up nodes of an existing
pipeline, plan it again with `NODES=` and apply.

## Removing one

`make pipeline-remove NAME=pipeline-1` asks for confirmation, has Terraform delete the
namespace with everything in it and the marks on the nodes, and deletes the saved division.

## When it does not work

| You see | Do |
|---|---|
| `the profile declares no service.<name>.cpus / .memory` | Add the `service.*` lines to the profile |
| `NOT PLACED: <service> … fits on no node` | Make the service smaller in the profile, move others to make room, or add a machine |
| `refused: … needs … ; <node> has … left` | The move does not fit; the numbers say by how much |
| `no test node is free for <name>` | No node is joined, the cluster does not answer (`make cluster-status`), or every node belongs to another pipeline (`make pipeline-list`) |
| `<name> is testing commit … one commit at a time` | Another run holds the pipeline; wait for it |
| `<name> is planned but not applied` | `make pipeline-apply NAME=<name>` |
| `service <s> did not become ready within … min` (exit 96) | The pod list printed below it says why; `KEEP=1` and `kubectl -n <namespace> describe pod …` to look. Raise `pipeline_ready_minutes` if it is only slow |
| `the project's pipeline_build failed` (exit 96) | Run that command by hand in a clean checkout of the commit |
| `terraform is not installed` | Install Terraform on the primary |
| `<stack> has no kustomization.yaml` | The project has not shipped its test stack as cluster manifests yet |
