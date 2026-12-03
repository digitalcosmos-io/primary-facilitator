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
- **A run's first fetch of the commit was refused and the second worked.** The job's log:
  `fetch attempt 1 failed, trying again: … Connection refused`, then `fetched on attempt 2`. The
  retry did its work; the source service was not yet accepting connections when the job started.
  Seen once, on the first run after the primary had been restarted.
- **The session's command was stopped while its run was on the cluster, and the run went on.**
  As designed. What the operator then had was a run nobody was following: `status` showed it
  `running`, and nothing said which session, if any, would read its verdict.
- **The same stage of the same commit ran twice within six minutes.** The session's command was
  stopped, its run went on and passed (593 s); the session, resumed, ran its verify again and a
  second run of the same stage and commit started, for another ten minutes of a node, while a
  passed verdict for exactly that was in `status`. A pipeline request joins a run of the same
  commit; a stage run does not, and the helper does not look.
- **The parts that stayed local were what loaded the operator's machine.** During that second
  verify two single-container suites ran side by side on the operator's machine and its
  one-minute load went above 22 on 12 CPUs, while three nodes stood free.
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
| Docker suites have no stage | A section in runbook 3 for a stage that starts containers (`inner_docker`), with what to expect of its size and time; `project init` could list the project's make targets that look like verification and are not stages |
| Same stage and commit run twice | The helper, before starting a run: join a run of this stage and commit that is still going, and offer (or by a manifest setting, take) a verdict of it that already exists, saying so in its one line |
| `pipeline status` wording | `no pipeline for this project on this cluster` without `not usable`, and exit as for an empty list |

## Open

- Why the stage's time doubled between the two groups of runs: the commit, the image, the CPUs
  the run got, or the machine it was started from. A later run started from the primary, on the
  same node and image as two of the slow ones, took 593 s again: so it is neither the image nor
  where the run was started. What remains is the commit, or what else the node was doing.
- Whether an agent session, told only what the kit's instructions say, sends Docker-backed
  suites to the cluster once stages for them exist, or needs more than the instructions.
- What the session reports back as friction. This list is added to as it does.
