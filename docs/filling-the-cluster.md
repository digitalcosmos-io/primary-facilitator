# Design: several clients filling the cluster

**State: proposed. Of "What to build", steps 1–4 exist and step 5 in part; "What exists" is in the tree today.**
The aim: several machines and sessions verify at the same time, the cluster's CPUs are busy
while anyone is waiting, and every choice can be made from the command line. Where the numbers
come from: `findings/a-consuming-session-observed.md`, one lab of four unequal nodes.

## The problem, from four sides

- **A project.** It knows what a change touches (its own map of parts and what verifies each)
  and what each part needs running beside it: nothing, one throwaway container, a few services,
  the whole stack. It declares one stage, so everything that starts a container stays on the
  machine that asked. One such suite held that machine for 64 minutes, twice in one night, while
  the cluster ran nothing.
- **The scheduler.** A run takes the largest size that fits a node when it is asked for
  (`pick_size` in `scripts/test.sh`). The first to ask takes most of a node; the next waits or
  goes small. A stage that reserved 5 GiB peaked at 1 GiB, so fewer runs fit than could.
- **Several clients.** Two sessions verify the same commit, or one session verifies it again
  after an interruption: four of ten runs in one night repeated a verdict that existed. Nothing
  joins them.
- **The operator.** The settings that decide all this live in three places (the manifest, the
  cluster's configuration, make targets on the primary) and some cannot be seen or changed from
  the command a session uses.

## The decision: weight is a stage's size, not a pipeline

A project's "how heavy is this test" becomes stages of a declared size. A pipeline stays what
it is: the answer for one stack too large for any one node.

| Weight | What the test needs | Runs as | Fills |
|---|---|---|---|
| none | the checkout | a stage | any node |
| light | one container it starts and removes | a stage with `inner_docker`, small size | the small nodes first |
| medium | a few services and a suite against them | a stage with `inner_docker`, cut into `shards` | several nodes at once |
| heavy | a stack larger than the largest node | a pipeline, its services divided among all nodes | the whole cluster, one commit at a time |

Why not a pipeline for each weight: a node belongs to one pipeline and a pipeline serves one
commit at a time (`runbooks/07-pipelines.md`). Nodes held for a light pipeline stand idle while
medium work waits. Stages go wherever there is room.

The project says which stages a commit needs; the facilitator places them. That keeps the rule
of `integration.md`: no command here reads a backlog or knows what a change touches.

## What exists and is used as it is

| Need | Already there |
|---|---|
| Only the stages this commit needs | `changed_stages` in the manifest; `primary-facilitator run --changed` |
| Stages side by side, in the order their needs allow | `stage.<name>.needs`; `run --stages A,B` |
| A stage at more than one size | `stage.<name>.size.<label>.*`; the job is told what it got |
| One suite on several nodes | `stage.<name>.shards` |
| A stage that starts containers | `stage.<name>.inner_docker = 1`: a Docker daemon of the job's own |
| The faster node for a hungry stage | `stage.<name>.prefers = cpu \| disk` |
| Who goes first in the queue | `--priority new\|fix\|land`; a waiting run is never evicted by a later one |
| No client taking everything | `client_max_runs`, `make client-limit` |
| Where a stage runs | offload levels: on the call, for a session, in the manifest |

## What to build

In this order; each is useful without the next.

1. **One verdict per stage and commit — built for a verdict that exists.** A request for a
   stage that passed for the commit returns that run, with one line saying so, before the
   commit or the project is put on the cluster; `--fresh` asks again, `verdict_reuse = off`
   turns it off. It holds while the runner image and the stage are as they were and the run's
   log is kept. Only a pass is kept: a red stage runs again. A request while the same stage
   of the commit is still running follows that run (written and tested against a scripted
   cluster; not yet run on a lab). This is the largest saving
   with several clients, and the only one that needs no change in any project.
2. **Requests that match use — built.** `benchmark` has reserved against used and, under
   `Sizes worth a look`, a line per size and node when the memory reserved is more than twice
   the peak (with the amount that would hold it; none for a size that ran out of memory), or
   the CPUs used are under half of those reserved. The project changes its manifest; nothing is
   resized behind its back.
3. **A policy for sizes, set by the operator — built.** `size_policy` in the cluster's configuration:
   `speed` (the default: the largest size that fits) or `throughput` (the smallest size while another
   run of any project is waiting, the largest when none is). `--size` on a call still overrules.
4. **Capacity for a size that is not a stage yet.** `capacity --cpus N --memory M` (built;
   `--count K` is not): how many would fit now and ever, and on which nodes (`asked` in `--json`). It answers "does this suite fit one node, or is
   it a pipeline" before anything is declared.
5. **Everything on the one command — built for the level.** `primary-facilitator policy` prints
   which offload level holds for a project on this machine and where it comes from, each
   stage's mark, the busy threshold and whether verdicts are reused; `policy set offload
   LEVEL|default` gives one machine its own level, which the helper reads between the session's
   variable and the manifest. **Not built:** the size policy, a client's limit and the
   project's priority default in the same answer; `policy set` for the cluster's own settings;
   `run --shards N` for one call.
6. **A division without the dialog.** `make pipeline-plan ACCEPT=1` takes the proposal as it
   stands (built); sizing services from what was measured (`--from-benchmark`) is not built. The
   dialog stays for an operator who wants to move things.
7. **A node shared when its pipeline is idle.** Stages may use the nodes of a pipeline that no
   run holds, and are not started there while one does. This is the open question at the end of
   `findings/pipelines-across-nodes.md`; without it, making the pipeline costs the stages their
   nodes.

## What a project does

Nothing here does it for the project, and the kit's instructions should say so:

- A stage per part that starts containers, with sizes it measured, the worker count and any
  container limit following `PRIMARY_FACILITATOR_CPUS`. A stage that keeps a two-CPU limit on a
  six-CPU job is as slow as the machine it left.
- `changed_stages`: its own command printing the stages a commit needs.
- Its verify command calls `run --changed` through the helper, once, and prints one verdict.
- Only for the heavy weight: the stack as manifests and an image per commit
  (`runbooks/07-pipelines.md`).

## What it should give on a lab like the one measured

28.5 CPUs and 53.6 GiB offered by four nodes (11, 7, 7 and 3.5 CPUs). Estimates, to be replaced
by measurements as each step lands.

| Case | Today | After |
|---|---|---|
| The same commit verified again after it passed | a run each time | one run; the rest answered from it |
| The same commit asked for twice at the same moment | two runs | one run; the second request follows it |
| A ten-minute, six-CPU stage, many clients | 4 at once | 4 at once at `speed`; up to 8 at half speed at `throughput`, once it reserves 2 GiB |
| A suite with seven services, an hour on one machine | not on the cluster | 4 shards of 4 CPUs on three nodes; expected a quarter of the time or less |
| A stack that fits no node | not on the cluster | one pipeline over all nodes |

## Not in this design

- Evicting a run that has started. A verdict half computed is worth more than the place.
- Reading a project's backlog, tickets or labels to decide a weight.
- A second scheduler. Kubernetes places the pods; this only decides what is asked of it.

## Open

- Whether `throughput` should also hold back a client's second run while another client waits,
  or leave that to `client_max_runs`.
- Whether a verdict should stop holding after some time, for stages that read something
  outside the commit and the image (a registry, a clock).
