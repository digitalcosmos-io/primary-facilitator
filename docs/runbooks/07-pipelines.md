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
  `pipeline_image.<key>` (`PRIMARY_FACILITATOR_COMMIT` and `PRIMARY_FACILITATOR_PROJECT` are set
  too). Leave it out when the stack uses only public images.
- `pipeline_stages` are ordinary stages. Inside a job the stack is reached as
  `<service>.$PRIMARY_FACILITATOR_PIPELINE_NAMESPACE`; a stage with shards reads
  `PRIMARY_FACILITATOR_SHARD` and `PRIMARY_FACILITATOR_SHARDS` to take its part.

| # | Run | You should see |
|---|---|---|
| 1 | `make pipeline-run NAME=pipeline-1 DRY_RUN=1` | The plan: build, apply, wait, each test job with its shard, removal |
| 2 | `make pipeline-run NAME=pipeline-1` | `pipeline-1 taken for commit …`, `building the images`, `<service> ready on <node>` per service, `the stack is up`, each job's log, `removing the stack`, then `passed`, `failed`, `not-prepared`, `no-verdict` (93), `timed-out` or `cancelled` with the exit code |

`REF=<commit>` tests another commit than the checkout's `HEAD`. The exit code is the stages'
verdict; **96** means the stack could not be built, applied or made ready, which is not a test
failure; **93** that the run passed its time limit; **130** that it was cancelled.

## Who holds a pipeline, and a run that outlives your terminal

A pipeline tests one commit at a time, so whoever uses it holds a **claim** on it: who asked,
for which commit, since when, at which step. Two requests in the same moment cannot both get
it; the one that loses is told who holds the pipeline.

The run belongs to the primary, not to the terminal that asked: `make pipeline-run` starts it
detached and then only follows its log. Ctrl-C, a closed terminal or a lost connection stop
the following and leave the run alone.

| Run | For |
|---|---|
| `make pipeline-status` | every pipeline: `free`, `running`, `kept` or `abandoned`, the commit, who asked, since when, the step (`building`, `stack`, `testing: …`, `removing`) |
| `make pipeline-status NAME=pipeline-1` | the same, and its last ten runs with who asked, the verdict and the seconds |
| `make pipeline-run NAME=pipeline-1 WAIT=0` | start a run and come back at once |
| `make pipeline-wait NAME=pipeline-1` | follow the run to its end and exit with its code; for a run that has ended (`RUN=…` from the status table, or the newest), its log and its code |
| `make pipeline-logs NAME=pipeline-1` | the log of the newest run, or `RUN=…` |
| `make pipeline-cancel NAME=pipeline-1` | stop the run: its build, its test jobs and its stack go, the pipeline is free |
| `make pipeline-release NAME=pipeline-1` | give back a pipeline nobody works on: a kept stack, or a run that is gone |

## Asking without naming a pipeline: the queue of a project

`make pipeline-run NAME=…` takes the named pipeline now or is refused. When several people or
agents ask, use a **request** instead: it names the project and the commit, not a pipeline.

```sh
make pipeline-request                      # PROJECT=<name> when several are registered; REF=<commit>; WAIT=0; KEEP=1
```

| What happens | |
|---|---|
| A pipeline of the project is free | the request takes it and becomes a run, as `pipeline-run` |
| Every pipeline of the project is taken | the request waits its turn, first come first served, and takes whichever comes free first; the command prints its place in the queue |
| The same commit is already being tested | the request joins that run: same log, same verdict, no second run |
| The same commit already waits | the request joins the one that waits |

From a project's directory the same is `primary-facilitator pipeline request` (then `pipeline
status`, `pipeline wait`, `pipeline cancel` for the commit of that directory), which is what a
project's workflow and an operator machine that is a client use; see runbook 8. Each takes
`--json` (or `--field NAME`): `pipeline status --json` gives `pipelines` (pipeline, state,
commit, from, since, step) and `waiting`; `request`, `wait` and `cancel` print their log on
stderr and one answer on stdout (`verdict`: passed, failed, cancelled, submitted, not-usable or
infrastructure, with `exit_code`), and exit with the same code as without it.

In the project's own `make`, the kit's helper does the asking and falls back to the local
command when no pipeline can be used: `primary-facilitator.sh pipeline -- <local command>`, or
`$(call on-primary-facilitator-pipeline,$(MAKE) test-stack)` with the kit's make fragment.

A request, like a run, belongs to the primary: Ctrl-C or a lost connection stop the following
and leave the request in the queue. Asking again for the same commit joins it again.

- `make pipeline-status` lists what waits under `WAITING`: the request, the commit, who asked,
  since when, in the order they will be served.
- `make pipeline-cancel REQUEST=<id>` takes a waiting request out. One that has become a run is
  stopped with `make pipeline-cancel NAME=<its pipeline>`.
- `pipeline-run NAME=…` does not look at the queue: it is the operator's way to take a free
  pipeline at once, ahead of those waiting.
- After a restart of the primary the requests that waited are gone; ask again.

## The nodes of a pipeline during a run

A node belongs to one pipeline, and while a run holds the pipeline its nodes belong to that run:

| | |
|---|---|
| Before anything is built | the run checks that every node of the division is ready, takes work and carries the pipeline's mark; if not it ends with exit 96 and names the node |
| For the length of the run | the nodes carry a taint (`primary-facilitator/pipeline=<name>:NoSchedule`) that only this run's stack and test jobs are let past. Work already running there finishes; nothing new of anyone else starts |
| The run's test jobs | are selected onto the nodes of their pipeline only, so two pipelines never take each other's room |
| Other runs meanwhile | `primary-facilitator capacity` and `make project-capacity` show those nodes with nothing free, and a run's size is chosen without them. A job that fits nowhere else waits until the pipeline is given back |
| When the run ends, is cancelled or passes its time limit | the taint is removed. A kept stack (`KEEP=1`) keeps the nodes closed until `make pipeline-release` |

Between runs the nodes are ordinary test nodes: jobs use them. The quota of the pipeline's
namespace bounds the stack; the test jobs are bounded by the nodes themselves, since they can
run nowhere else.

After a restart of the primary in the middle of a run the taint is still there (the pipeline
shows `abandoned`): `make pipeline-release NAME=…` removes it, and so does the next run.

## Credentials for the services of the stack

A service that needs a password, a key or a token receives it from one of two Secrets that a
run creates in the pipeline's namespace before the stack, and removes with it.

| Step | Do | Expect |
|---|---|---|
| 1 | Variables: write them as `KEY=value` lines into `config/local/secrets/<project>/pipeline.env` on the primary (mode 600) | the Secret `primary-facilitator-env`, one key per variable |
| 2 | Files: put each under `config/local/secrets/<project>/` and name it in the project's local profile, `pipeline_secret_file.<id>.source = <file name>` | the Secret `primary-facilitator-files`, the file under the key `<id>` |
| 3 | In the project's manifests, name the two: `envFrom: [{secretRef: {name: primary-facilitator-env}}]`, or a volume with `secret: {secretName: primary-facilitator-files}` | a workload that names a Secret that is not there does not start; `optional: true` lets it |
| 4 | `make pipeline-run NAME=<pipeline> DRY_RUN=1` | a line `secrets in <namespace>, removed with the stack: …` with names only |
| 5 | `make project-check` | a row `secret:pipeline.env` and a row `stack-secret:<id>` per file |

- **Names are printed, contents never**: not in the plan, not in the run's log, not on a command
  line. kubectl reads the files itself.
- **A named file that is missing stops the run before it takes the pipeline.** A source must be
  a file under the project's secrets directory.
- **The stack does not get the jobs' secrets**, and the jobs do not get the stack's: `env` and
  `secret_file.*` are for jobs, `pipeline.env` and `pipeline_secret_file.*` for services. A value
  both need is written twice.
- **Use credentials made for the lab.** A Secret is readable on every node that runs a pod using
  it, and by anyone who can read the cluster's configuration on the primary.
- With `KEEP=1` the Secrets stay with the kept stack until `make pipeline-release`.

## Limits and leftovers

- **A time limit for the whole run**: `pipeline_run_minutes` in the profile (default 120),
  build and stages included. A run past it is stopped like a cancelled one and recorded as
  `timed-out`, so a build that hangs does not hold the pipeline against everyone waiting.
- **`KEEP=1`** leaves the stack up after the run *and the pipeline taken* (`kept`), so the next
  run cannot start on top of it. `make pipeline-release` removes the stack and frees it.
- **A fresh stack every time**: before it applies anything, a run removes whatever an earlier
  run left in the pipeline's namespace.
- **`abandoned`** is a claim whose run is gone (the primary was restarted). A claim younger
  than half a minute is never called that: its run is still being started. The next
  `pipeline-run` takes it over and says so; `pipeline-release` frees it without running.
- Logs and verdicts are kept under `config/local/pipelines/<name>/runs/`.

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
The name is then free for another project's pipeline. From a shell without a terminal the
question cannot be asked and the command stops at `/dev/tty`; look with `DRY_RUN=1`, then add
`CONFIRM=yes`. The project's profile under `config/local/projects/` stays.

## When it does not work

| You see | Do |
|---|---|
| `node … does not carry the mark of pipeline-1, or has left the cluster` | `make cluster-status`; if the node is in the cluster, `make pipeline-apply NAME=pipeline-1` puts the mark back; if it is gone for good, plan the pipeline again without it |
| `node … is not ready or is held back from work` | It is off or cordoned: `make node-resume NODE=…` (runbook 5), then run again |
| An ordinary run waits with `untolerated taint {primary-facilitator/pipeline: …}` | A pipeline run holds those nodes. It starts when the run ends: `make pipeline-status` |
| Jobs avoid some nodes although no pipeline runs | A run was killed with the primary: `make pipeline-status` shows `abandoned`; `make pipeline-release NAME=…` |
| `pipeline-1 is taken: commit …, asked for by …, at step: …` | Another run holds it. `make pipeline-request` to wait in turn, `make pipeline-wait NAME=pipeline-1` to follow that run, or `make pipeline-cancel` if it should stop |
| A request waits and nothing moves | `make pipeline-status`: every pipeline of the project is `running`, `kept` (release it) or not applied. A request never takes a kept pipeline |
| `pipeline-1 holds a stack that was kept (KEEP=1)` | `make pipeline-release NAME=pipeline-1` |
| `the run took longer than … min (pipeline_run_minutes)` | Read `make pipeline-logs NAME=pipeline-1` for the step that hung; raise `pipeline_run_minutes` in the profile if the run is simply long |
| `the run ended without recording a verdict` | The run's process was killed hard (a restart of the primary). `make pipeline-release NAME=pipeline-1`, then run again |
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
