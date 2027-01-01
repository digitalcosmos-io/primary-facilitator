# Runbook 4 — Run and read a verification

Day to day. **State: proven.** Run `primary-facilitator` from anywhere inside the project (a worktree counts).
The same exists as `make test-*` in this repository with `PROJECT=<name>`.

## Before starting several runs

```sh
primary-facilitator discover     # usable / not usable: <reason>
primary-facilitator capacity     # free per machine; per stage: the size it would get, how many fit now
```

"would queue" means nothing is free for that stage: starting more runs of it gains nothing.

`<stage> never runs on <node>: …` names capacity that stage leaves idle whatever is free. When
its smallest size is more than the node offers, runs of it wait while that node has nothing to
do: give the stage a size that fits the node (`stage.<name>.size.<label>.*`, from what
`primary-facilitator benchmark` shows its runs used), or cut it into `stage.<name>.shards`. When
the node is the primary and the stage starts containers, it is the operator's setting
(`primary_privileged_jobs`, runbook 2). `primary-facilitator project audit` warns of the first.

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

Runs of one priority start in the order they were submitted, among those a free place is large
enough for: a smaller run may still start before a larger one that waits, and now and then one
submitted seconds before a place comes free.

**Several stages at once.** `make test-run` without `STAGE=` runs every stage of the profile:
stages that do not need each other are submitted together and run side by side on whatever
machines have room; a stage that names others in `needs` starts after they pass. If a stage
fails, the stages waiting on that round are not started, and the command says which.

**A stage cut into shards** (`stage.<name>.shards = N`) starts N jobs, each on a node the others
are not on when there is room. The run has one id; its shards are `<id>-s1`, `-s2` …. `wait`,
`logs` and `cancel` on the id cover all of them, and the run passes when every shard passes.
With `stage.<name>.on_shard_failure = stop` in the manifest, the first shard that ends with the
stage's own red code stops the shards still going, each says `stopped: shard <id> of the run
failed`, and the run gives its verdict at once rather than after its slowest shard. A shard that
ends with 90 to 99 or is killed for memory does not stop the others. The default, `finish`, lets
every shard run to its end, for every failure of the suite in one run.

**A stage that passed for a commit is not run again for it.** The second request prints
`[<run>] verdict reused: …`, exits 0 at once and takes no node; `--json` carries
`"reused": true` and the earlier run's id, and `primary-facilitator logs <run>` is its log. It holds
while the runner image and the stage are as they were and the log is kept, so a rebuilt image
or an edited stage runs again by itself; the run then says so before it starts, `stage <stage>
of <commit> passed before, and that verdict is not reused: …`, with the reason (the runner image
it was reached with and this one's, a changed stage, `--fresh`, `verdict_reuse = off`, a log no
longer kept). A red stage always runs again. To insist:

```sh
primary-facilitator run <stage> --fresh            # a new run although one passed (FRESH=1 with make test-run)
```

**The size a run takes.** With no size named on the call, a run takes the largest size of the
stage that fits a node now (`size_policy = speed`, the default). With several clients sharing the
cluster, `size_policy = throughput` in `config/local/cluster.conf` makes a run take its smallest
size while another run of any project waits for a node to have room (the scheduler left it for
want of CPU, memory or run slots; a run still pulling its image does not count), and prints one line saying so; when
none waits it takes the largest that fits. More runs at once, each slower. `--size` (SIZE=)
still decides.

A size larger than every node the run may use offers when idle is refused before anything is
submitted (`… fits no node this run may use, even an idle one: …`), instead of waiting in the
queue for ever. A size that fits an idle node but no node now is accepted and waits.

A run already waiting that no node of the cluster can ever take (nodes out of scheduling or off
count as able) is marked `can never start: …` in `make test-queue`, and its follower cancels it
(93). `max_queue_minutes = <n>` in `config/local/cluster.conf` cancels any run that waited `n`
minutes for a node (93); 0, the default, sets no limit.

`verdict_reuse = off` in `config/local/cluster.conf` turns it off for every project. **A run that
is still going is joined.** Asking for a stage of a commit while a run of it, with the same
runner image and stage, is still going prints `[<run>] joined: …`, starts nothing and follows
that run to its verdict; `--json` carries its id. `--fresh` starts another beside it. A verify
that was cut off can therefore simply be repeated. If the joined run is killed for memory, the
request that started it submits it again at the next size up and the joined request follows that.

**The primary keeps every run it submits.** Beside the command that asked for it, the primary
starts a follower of its own, detached from any session (`[dry-run] … keep <run> on the
primary`). When the run ends it saves the logs under `config/local/state/runs/<project>/` and,
for a pass, keeps the verdict, even when the client that asked has gone: its connection
dropped, the machine slept, the session was stopped. What it printed is in
`config/local/state/keepers/<project>/<run>.log`, kept a week. What it does not do is submit a
run killed for memory again at a larger size; only the command that asked does that. A pipeline's
runs are left to the pipeline run, which is already the primary's.
The follower holds none of the command's output, so `run --detach` returns as soon as the run is
submitted, from a client too.

The first run after the profile or the runner changed rebuilds and pushes the image first; that
takes a minute or two and is printed.

## Where a project's stages run on this machine

A project's verify command decides by its **offload level**: `all` (the default) is the cluster
when it is usable and the project's local command when it is not; `off` is always local; `only`
is the cluster or nothing. In the project:

```sh
primary-facilitator policy                         # which level holds here, and from where
primary-facilitator policy set offload off         # this machine never uses the cluster for this project
primary-facilitator policy set offload only        # this machine never runs it locally
primary-facilitator policy set offload default     # the project's manifest decides again
PRIMARY_FACILITATOR_OFFLOAD=off <the verify command>   # one session or one command only
```

The nearest setting wins: a call, then the session, then this machine, then the manifest. With no
`primary-facilitator` installed at all, the project's command runs locally whatever is set: the
helper it copied needs nothing from this repository to do that. `project audit` shows a level
set for the machine, so it is not forgotten.

## A stack to work against

When you need the project's stack running, not a test run of it, the cluster keeps one for you
(the manifest's `stack.*` keys; `docs/stacks-for-clients.md`):

```sh
primary-facilitator stack up                  # this commit's stack, on a node; waits until it is ready
primary-facilitator stack open                # its ports on localhost, until Ctrl-C
primary-facilitator stack exec <service> -- <command …>
primary-facilitator stack logs [<service>]    # the bring-up, or one service's log
primary-facilitator stack status
primary-facilitator stack down
```

One stack per project and machine. It runs below every test run, so it waits when the lab is
full. Unused for `stack.idle_hours` (4), it is removed with everything in it; every `stack`
command counts as use. On the primary, `make test-stacks` lists every project's stacks and
`make test-stack-prune` removes the unused ones. From a client machine the same commands go
through the primary, and `stack open` carries the ports over the client's own connection:
written, not yet run on a lab.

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
| 93 | `infrastructure` | No verdict: out of memory, over the time limit, image not pullable, node lost; also `wait` on a gone run of which nothing is kept | The line before says which |
| 94 | — | No usable facilitator | `primary-facilitator discover` gives the reason |
| 95 | — | The command was used wrongly, or there is no such stage | The message says how |
| 96 | `infrastructure` | The run never became a job: the image or namespace could not be prepared, no node can take the stage's size, or the cluster refused it | The message names the step, or the size and what the nodes offer: give the stage a smaller size; runbook 6 |
| 97 | `stopped` | Stopped by the session that started it, or because it still waited and nobody followed it any more (`stopped by <who> at <when> (<why>)`): no verdict on the code | Run it again if it is still wanted |
| 130 | `cancelled` | Stopped by `cancel` (`cancelled by <who> at <when>`): no verdict on the code | Run it again if it is still wanted |

**Stopping a run.** `make test-cancel RUN=<id>` is yours and stops any run. An agent's session
has `primary-facilitator stop <id>`, which stops only what that session started; with
`--requeue --size small` a run that waits for a node its size rarely gets is submitted again at a
size more nodes can take, and whoever follows it follows the new one.

**Out of memory is retried once.** A stage that is killed for memory is submitted again at its
next size up, by itself, unless you named the size or there is none larger; the log shows both
runs. Only then does it end as 93.

**A run lost with its node is started once more.** A pod evicted by a drain (`node-reboot`,
`cluster-upgrade`, `cluster-leave`) or lost with its node is replaced by the job, once, and the
follower says `lost with its node (…): started once more as <pod>` and follows the new pod; the
log goes on in the same file. Lost a second time, it ends as 93. A stage that exits non-zero is
never retried.

**90 to 99 are never about the code.** Do not change code because of them.

**The first lines of a log are not a fault.** `waiting for the source to let this job in (first
try: … Connection refused)`, then `fetched the commit on try 2`: a pod that has just started is
not yet let through to the source. A log from before this wording says `fetch attempt 1 failed`
for the same thing. Look further down for why a run is red.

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
| `runs.tsv` | one line per finished run, however many places followed it: when, run, stage, size, node, CPU and memory reserved, seconds waited and run, result, CPU seconds and peak memory really used, who asked, whether the stage's own containers were measured (`containers`: `-`, `inner`, `inner-measured`), seconds held back by CPU limits (`throttled_s`, empty before it was measured). `status` shows the same figures for a run that ended |
| `summary.txt` | per stage, size and node: runs, passed, median / fastest / slowest, reserved against used; under `Sizes worth a look`, a size that reserves over twice the memory its runs peaked at (never one that ran out of memory) or whose runs used under half its CPUs; the last fifteen runs; the machines as `make node-benchmark` measured them |

For a stage that starts its own containers, `CPU and memory reserved` is the whole pod's: the
runner and its Docker daemon. Runs recorded before 0.2.4 hold the runner's share alone (met:
0.8 CPU and 2 GiB for a pod that reserved 4 CPU and 10 GiB); the `RESERVED` and `RESERV_MB`
columns, taken from a group's last run, are right again after its next run. A run whose
containers were not measured (marked `inner` in the `containers` column, or, before that mark existed, any run
of such a stage) is left out of `USED_CPUS` and `PEAK_MB` when its group has measured runs, and
`Read with care` says how many; a stage is known to start containers from the profile here or
from any of its runs, since a stage a client's manifest brings is not in the profile.

A record from before a run was recorded once may hold a run twice, once per `wait` that followed
it (seen with a run followed from the primary and from a client: counted as two runs, and
`mv: cannot stat …summary.txt.new` at the end of one log). To drop the repeats, on the primary:
`awk -F'\t' '!seen[$2]++' runs.tsv > runs.tsv.once && mv runs.tsv.once runs.tsv`; the next
finished run writes the summary again.

Read it before changing a stage's size or cutting a stage in parts:

- `USED_CPUS` near 1 against `RESERVED` 6 means the stage does one thing at a time: a smaller
  size frees the node for other runs and costs no time.
- `PEAK_MB` far below `RESERV_MB` means the memory can come down; close to it, the next run may
  be killed for memory.
- The same stage much slower on one node is that node's single core: see the machines table,
  and `stage.<name>.prefers = cpu` (or `disk`) to make the job lean to the faster node. It is a
  preference: with that node full the job runs elsewhere.
- A node a stage must not use at all (a disk too slow to sync, a database that stalls there in
  its setup): in this primary's `config/local/projects/<name>.conf`, the lab's own file,
  `stage.<name>.node_label = primary-facilitator/role=test` keeps it off the primary, or any
  `key=value` a node carries (`kubectl label node …`). The local file's wins over the manifest's.
  A run's size is then chosen from those nodes alone, and `capacity` names the others.
  Measure the disk with `dd if=/dev/zero of=/var/tmp/f bs=8k count=500 oflag=dsync`: a few
  milliseconds a write is ordinary for an SSD, tens is slow.

The usage comes from the job's own accounting, printed as its last log lines: `used: …` for
the runner, and for a stage that starts containers in its private Docker daemon `inner used: …`,
sampled from that daemon; the record adds the two and marks the line `inner-measured`. Both
lines also carry `throttled_seconds`, the time CPU limits held the runner and the containers
back (a runner image from before 2026-12-11 does not measure it). What such a stage reserved is
the whole pod (runner and daemon). A line marked `inner` had its containers unmeasured: the
summary lists it under "Read with care" and suggests no size from it. Runs from before usage
was recorded have none. The files are plain text and yours: delete `runs.tsv` to start over.

## How the cluster has done lately

```sh
make cluster-report              # the last 72 hours; HOURS=24 for one day, PROJECT=<name> for one project
```

First the machines and the queue as they are now, then the runs that ended in that time, from the
same record: how many passed, failed, were stopped or gave no verdict, with times and waits per
day, per stage and per node. `SHARE` shows the stage that takes the most machine time, and
`CPU_RESERVED` how much of a node the runs asked for. Each shard counts as a run.

Last, the failed runs, grouped by the first failed test their log names. `INTERMITTENT` means the
same commit also passed that stage: the code alone does not explain the failure. A group of several
runs on different commits without that mark is as likely a broken test as broken code. The reason is
read from the log by the forms common test runners print, so it is a pointer: read the log itself
with `make test-logs RUN=<id>`. Read only.

## Find a run again

```sh
primary-facilitator status            # runs of this project: stage, size, state, machine, seconds; for one that
                                      # ended, what it used (CPU seconds, memory peak, time held back by CPU limits)
primary-facilitator queue             # each run that waits: its place, what it waits behind, where and when
primary-facilitator benchmark --stage <stage> --node <node> --last 30
                                      # the recorded runs, once status no longer has them (a day
                                      # after they end): their ids, results and times
primary-facilitator logs <run id>     # the full log: from the pod, or the copy kept on the primary once it is gone
primary-facilitator wait <run id>     # follow a detached or interrupted run to its verdict; exits with its code
primary-facilitator cancel <run id>    # whoever follows the run then reports it CANCELLED, exit 130
make test-queue      # across projects: free capacity, running / pending, why a run waits
```

Logs are kept under `config/local/state/runs/<project>/`. Pods are removed a day after a run.
`wait` on a run the cluster no longer has answers from what the primary kept, as a follower
would have ended it: the cancel mark (130), the run's record (its own code: `ended at …, passed`;
a run that ran out of memory: 93), the last line of its kept log; for a run cut into shards, the
same of each shard (a red shard first, then a cancel, then no verdict; passed when all passed).
With none of these, 93 and `the primary kept no end of it`, which is no verdict on the code.
