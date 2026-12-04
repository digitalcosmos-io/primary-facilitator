# Runbook 4 — Run and read a verification

Day to day. **State: proven.** Run `primary-facilitator` from anywhere inside the project (a worktree counts).
The same exists as `make test-*` in this repository with `PROJECT=<name>`.

## Before starting several runs

```sh
primary-facilitator discover     # usable / not usable: <reason>
primary-facilitator capacity     # free per machine; per stage: the size it would get, how many fit now
```

"would queue" means nothing is free for that stage: starting more runs of it gains nothing.

## Start a run

```sh
primary-facilitator run <stage>                    # the commit you are on; it does not need to be pushed
primary-facilitator run <stage> --ref <commit>     # another commit of this repository
primary-facilitator run <stage> --size large       # insist on a size instead of taking what fits
primary-facilitator run <stage> --priority land    # jump the queue (new < fix < land); never stops a running run
primary-facilitator run <stage> --detach           # submit and return
primary-facilitator run <stage> --on-primary       # on this machine: for when the lab is off
primary-facilitator run <stage> --json             # one JSON object with the verdict on standard output
```

**Several stages at once.** `make test-run` without `STAGE=` runs every stage of the profile:
stages that do not need each other are submitted together and run side by side on whatever
machines have room; a stage that names others in `needs` starts after they pass. If a stage
fails, the stages waiting on that round are not started, and the command says which.

**A stage cut into shards** (`stage.<name>.shards = N`) starts N jobs, each on a node the others
are not on when there is room. The run has one id; its shards are `<id>-s1`, `-s2` …. `wait`,
`logs` and `cancel` on the id cover all of them, and the run passes when every shard passes.

**Asking twice runs twice.** A second `run` of a stage and commit that is running, or that has
a verdict, starts another run: nothing joins them yet (`docs/filling-the-cluster.md`). Before
repeating a verify that was cut off, read `primary-facilitator status`; the run went on.

The first run after the profile or the runner changed rebuilds and pushes the image first; that
takes a minute or two and is printed.

## When the lab is off

`primary-facilitator discover` then says "not usable: no test node is ready", and a project's
verify command runs locally, as it should. To run a stage as a job anyway — to try a stage, or
to test a change to the tool — add `--on-primary` (`ON_PRIMARY=1` with `make test-run`): the job
runs on this machine at the stage's smallest size. It is for the operator, deliberately: the
consumer helper never uses it, because it puts the load back on the machine the cluster is
meant to relieve. `wait`, `logs`, `status` and `cancel` work whether the lab is on or off.

## Read the result

| Exit code | Verdict | Meaning | What to do |
|---|---|---|---|
| 0 | `passed` | The stage's command succeeded | — |
| the stage's own (1–89, 100+) | `failed` | The code under test failed the stage, or the stage refused in its own way | Read the log |
| 90 | `infrastructure` | The commit could not be fetched | Runbook 6 |
| 91 | `infrastructure` | Bad job input (a secret file not mounted, a bad setting) | `make project-check` |
| 92 | `infrastructure` | The job's Docker daemon did not start | Run again; then runbook 6 |
| 93 | `infrastructure` | No verdict: out of memory, over the time limit, image not pullable, node lost | The line before says which |
| 94 | — | No usable facilitator | `primary-facilitator discover` gives the reason |
| 95 | — | The command was used wrongly | The message says how |
| 96 | — | The project could not be prepared on the cluster (image, namespace) | The message names the step; runbook 6 |

**Out of memory is retried once.** A stage that is killed for memory is submitted again at its
next size up, by itself, unless you named the size or there is none larger; the log shows both
runs. Only then does it end as 93.

**90 to 99 are never about the code.** Do not change code because of them.

**The first line of every log is not a fault.** `fetch attempt 1 failed, trying again: …
Connection refused`, then `fetched on attempt 2`: a pod that has just started is not yet let
through to the source. Look further down for why a run is red.

A run tests the **commit** the tree is on. `primary-facilitator run` says so when something is
uncommitted; the project's own verify command (the consumer helper) then runs locally instead.

## What runs cost: the project's record of measurements

Every finished run adds one line to a text file on the primary, and a summary is written again
from it:

```sh
primary-facilitator benchmark    # in the project; the same for an agent session and from a client
make project-benchmark           # on the primary, PROJECT=… when there are several
```

| File, under `config/local/state/benchmarks/<project>/` | What |
|---|---|
| `runs.tsv` | one line per finished run: when, run, stage, size, node, CPU and memory reserved, seconds waited and run, result, CPU seconds and peak memory really used, who asked |
| `summary.txt` | per stage, size and node: runs, passed, median / fastest / slowest, reserved against used; under `Requests against use`, each size that reserves more than twice the memory its runs held or more than twice the CPUs they used, with the manifest line that would fit; the last fifteen runs; the machines as `make node-benchmark` measured them |

Read it before changing a stage's size or cutting a stage in parts:

- `Requests against use` names a size only after three measured runs at what it reserves now.
  It suggests no less memory for a size that ran out of memory, nor for a stage that starts its
  own containers, whose memory is not measured. The manifest is the project's to change.

- `USED_CPUS` near 1 against `RESERVED` 6 means the stage does one thing at a time: a smaller
  size frees the node for other runs and costs no time.
- `PEAK_MB` far below `RESERV_MB` means the memory can come down; close to it, the next run may
  be killed for memory.
- The same stage much slower on one node is that node's single core: see the machines table,
  and `stage.<name>.prefers = cpu` (or `disk`) to make the job lean to the faster node. It is a
  preference: with that node full the job runs elsewhere.

The usage comes from the job's own accounting, printed as its last log line (`used: …`). It
does not include containers a stage starts in its private Docker daemon. Runs from before this
was recorded have no usage. The files are plain text and yours: delete `runs.tsv` to start over.

## Find a run again

```sh
primary-facilitator status            # runs of this project: stage, size, state, machine, seconds
primary-facilitator logs <run id>     # the full log: from the pod, or the copy kept on the primary once it is gone
primary-facilitator wait <run id>     # follow a detached or interrupted run to its verdict; exits with its code
primary-facilitator cancel <run id>
make test-queue      # across projects: free capacity, running / pending, why a run waits
```

Logs are kept under `config/local/state/runs/<project>/`. Pods are removed a day after a run.
