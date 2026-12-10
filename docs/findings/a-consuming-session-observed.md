# Finding: one integrated project's agent session, watched from the primary

**Status: observed on one lab with one integrated project, from 2026-12-03; a running list.
Nothing here is built yet. Each entry says what was seen and what would have prevented it.**
The project had copied the consumer kit, wrapped one entry point and added the agent
instructions. The question was whether its sessions then use the cluster without the operator
deciding anything.

## What was seen

- **The wrapped entry point was one no session called.** The project wrapped the target the
  kit's procedure led it to (a fresh-clone gate set), while its commands and workflows called two
  other verify targets, 26 files between them. `discover` said `usable`, the helper said
  `cluster`, and in practice every session verified on the operator's machine. Nothing the
  facilitator prints could have shown it: each answer was correct for the question asked.
- **A copied helper two features behind looked current.** The project's copy had no offload
  levels; `version` printed the same version and contract as the kit's, because adding the levels
  did not change `KIT_VERSION`. The project's own health check compared contracts, found them
  equal and said nothing.
- **"Use only the cluster" was the operator's first wish and the wrong setting.** Asked for runs
  to go to the cluster, the first answer was the cluster-or-nothing level in a settings file. The
  operator's next message was that they did not want to be responsible for the cluster being up.
  The level that matches the wish is the default; the name `only` reads as the answer to "only
  run tests on the cluster".
- **A forced level in a settings file is invisible afterwards.** It is read by every session,
  shown by none of `discover`, `status` or `doctor`, and outlives the reason it was set.
- **Tests that need Docker had no way to the cluster short of new stages.** One stage was
  declared. The suites that start containers had none, so they ran locally under the project's
  test lock whatever the level. `capacity` lists what declared stages would get; it cannot say
  that most of the project's verification is not a stage.
- **Once the session's own scoped verify was wrapped, the split was visible in one run.** The
  gate stage ran on a node while, in the same command and under the project's test lock, a suite
  of one changed part ran on the operator's machine in a single short-lived container (a language
  image, dependencies installed at start, a linter and a unit suite). A suite of that shape is
  the cheapest next stage to declare: one container, no services, nothing but the checkout.
- **Every run's log begins with a line that reads as a fault.** `fetch attempt 1 failed, trying
  again: … Connection refused`, then `fetched on attempt 2`, in each of the six runs read. The
  cause is known and written in `runners/image/run-stage.sh`: a pod that has just started is not
  yet admitted by the source's network policy. The retry does its work; the line is the first
  thing a session reads when it opens the log of a red run, and it is not why the run is red.
- **The session's command was stopped while its run was on the cluster, and the run went on.**
  As designed. What the operator then had was a run nobody was following: `status` showed it
  `running`, and nothing said which session, if any, would read its verdict. Met again later
  from a client whose machine went to sleep: the run passed with nobody to record it, its
  verdict was missing and the logs of three of its four shards were on the cluster only. Built
  since: the primary follows every run it submits with a detached follower of its own
  (runbook 4).
- **The same stage of the same commit ran twice within six minutes.** The session's command was
  stopped, its run went on and passed (593 s); the session, resumed, ran its verify again and a
  second run of the same stage and commit started, for another ten minutes of a node, while a
  passed verdict for exactly that was in `status`. A pipeline request joins a run of the same
  commit; a stage run does not, and the helper does not look.
- **It then ran four times, and none was a retry of a failure.** Four starts of the project's
  scoped verify for one unchanged commit, about ten minutes of a node each, three passed
  verdicts before the fourth began. The reasons, from the session: its command was stopped for
  the operator; the next one hit its own time limit; the third was red only because parts that
  run locally lacked their inputs on that machine; the fourth was the same after preparing them.
  Each time the stage's verdict already existed and only the local parts needed to run again.
  The session could not read `status` first and skip: the project's command starts the stage
  and the local parts as one, so the reuse has to be in the helper.
- **The parts that stayed local were what loaded the operator's machine.** During that second
  verify two single-container suites ran side by side on the operator's machine and its
  one-minute load went above 22 on 12 CPUs, while three nodes stood free.
- **A red verdict from the cluster was read correctly.** A run of a new commit failed with the
  stage's own code 2; its log named the gate and the line (a count in a document that no longer
  matched the tree). Nothing about the cluster was involved, and the log said so plainly.
- **A forced level outlived the file it was set in.** The cluster-or-nothing setting was put in a
  settings file, a session was started, and the setting was removed minutes later. The running
  session kept it in its environment for hours: when the cluster was not usable for one run it
  refused instead of running locally, and neither settings file nor profile showed why. Only the
  helper's own line named the variable.
- **Two sessions were given the same brief and each built it.** Two pull requests for one
  change, each with its own gate runs, until one was closed. Not the facilitator's to prevent
  (it never reads a backlog), but it is what `status` showed: runs of two branches for one
  purpose, with nothing but the commit to tell them apart.
- **Measured by the project, one commit: the cluster is not faster, it is elsewhere.** All gates
  on the operator's machine: 503 s, the project's test lock held 499 s. The clone set on the
  cluster: 606 s, the lock held 40 s. A hundred seconds slower to a verdict, and the machine
  free for all but 40 of them.
- **A suite that needs services was sent toward a pipeline, and fits one node.** The session
  brought up seven services on the operator's machine for one suite (three databases, two
  caches, a message emulator, the application container): about 7.4 GiB of limits together,
  held for 30 to 60 minutes a run. The watcher's first advice was a pipeline; two nodes of the
  lab could each hold all of it as one stage that starts its own containers. Nothing here says
  where one ends and the other begins: runbook 7 says "more than one machine has", and nothing
  offers the sum of a stack's limits to compare with `capacity`.
- **What that suite costs where it runs now.** One scoped verify of a two-file change held the
  project's test lock on the operator's machine for 64 minutes, with the stack up beside it and
  the machine's load between 5 and 10 on 12 CPUs. In the same two hours the cluster ran nothing:
  the branches under test were cut from a trunk that did not yet send its gates away, so the
  integration helped only the branch that introduced it until that branch landed.
- **The hour was a limit, not the machine.** During that suite the test container stood at its
  literal limit of 2 CPUs and 2 GiB with eight test workers inside it, each on a quarter of a
  core, while ten of the machine's twelve cores were idle. "Docker here is slow" was the
  operator's reason for wanting the cluster; a stage on a node that keeps the same limit and
  the same worker count would be exactly as slow. `PRIMARY_FACILITATOR_CPUS` reaches the
  stage's command, and nothing makes a limit written in a Compose file follow it.
- **A service nobody needed joined the stack by a setting of the machine.** An add-on started
  because a local environment file named it, timed out, and held 600 MiB while the suite, which
  pins another driver, never used it. A job has no such file, so the same suite in a fresh
  clone starts a different stack than on the machine it was developed on.
- **`pipeline status` answered `not usable`** for a project with stages and no pipeline. True of
  pipelines, and read at first as the project not being usable.
- **The same stage on the same node took about 590 s and about 1120 s** in runs a day apart,
  started from a client and from the primary. Cause not yet known (open, below).

## What would have prevented each

| Seen | Candidate change here |
|---|---|
| Wrapped target nobody calls | Runbook 3 and `consumer/README.md`: wrap the entry point the project's agents and commands call, and say how to find it. `status` (or `benchmark`) could show the date of the project's last run, so "usable, last run 9 days ago" is visible |
| Stale copy looks current | Change `KIT_VERSION` with every change of the helper's behaviour; `doctor`, run inside a project, compares the copy it finds with the installed kit and names the difference |
| `only` chosen by mistake | In the level table and in `status <stage>`: say next to `only` that nothing runs when the cluster is off, and that `all` is "the cluster whenever it is there" |
| Forced level invisible | The helper's `status` already names what decided the level; `primary-facilitator discover` could print a level forced by the environment, since that is the command sessions and operators read |
| Docker suites have no stage | A section in runbook 3 for a stage that starts containers (`inner_docker`), with what to expect of its size and time; `project init` could list the project's make targets that look like verification and are not stages (built: `project audit` lists them, `project suggest` prints the stage and recipe for each) |
| Same stage and commit run twice | The helper, before starting a run: join a run of this stage and commit that is still going, and offer (or by a manifest setting, take) a verdict of it that already exists, saying so in its one line |
| First log line reads as a fault | `run-stage.sh`: wait for the source to accept a connection before the first fetch, or say `waiting for the source to admit this pod` and keep `failed` for the attempt that gives up |
| Stage or pipeline unclear | Runbook 3: a stage with `inner_docker` is the answer while the services' limits and the suite fit the largest free node; say how to add them up, and let `capacity` answer for a size given on the call (`--cpus --memory`) before a stage exists (built) |
| A stage as slow as the local run | Runbook 3, for a stage that starts containers: read the limits and the worker count of the containers the suite runs in, and make both follow the size the job was given; `benchmark` already shows reserved against used, which is where a stage held at a quarter of its CPUs would show |
| `pipeline status` wording | `no pipeline for this project on this cluster` without `not usable`, and exit as for an empty list |

## Open

- Why the stage's time doubled between the two groups of runs: the commit, the image, the CPUs
  the run got, or the machine it was started from. A later run started from the primary, on the
  same node and image as two of the slow ones, took 593 s again: so it is neither the image nor
  where the run was started. What remains is the commit, or what else the node was doing.
- Whether an agent session, told only what the kit's instructions say, sends Docker-backed
  suites to the cluster once stages for them exist, or needs more than the instructions.
- What the session reports back as friction. This list is added to as it does.
