# Consumer kit

What a project copies into its own tree to use a primary-facilitator when one is installed, and
to keep working unchanged when none is. Nothing here is imported at run time: copy the files,
read them, own them. Design: `../docs/integration.md`.

| File | Copy it to | Does |
|---|---|---|
| `primary-facilitator.sh` | e.g. `tools/primary-facilitator/` | `run [--offload LEVEL] [--priority P] <stage> -- <local command>` (`PRIMARY_FACILITATOR_PRIORITY` gives a session's default priority: `new`, `fix` or `land`): the cluster when the offload level sends this stage there, a facilitator is usable and the tree is committed, else the local command; one line says which and why. `run-all <stage> '<local command>' …`: several stages side by side, each as `run`, one verdict line each, the first failing code. `pipeline -- <local command>`: the commit through a pipeline of the project (its test stack divided among the nodes), waiting its turn, else the local command; heavy unless `stage.pipeline.offload` says otherwise. `status [<stage>]`; `version` |
| `test-primary-facilitator.sh` | next to it | The helper's own assertion suite. It needs only bash, git and the helper, and stands in for the cluster with a stub it writes itself. Run it after copying and after every update |
| `primary-facilitator.mk` | next to it, or where the project keeps its make fragments | `$(call on-primary-facilitator,<stage>,<local command>)` for a Makefile, `$(call on-primary-facilitator-pipeline,<local command>[,<helper options>])` for a pipeline, and the targets `primary-facilitator-status` and `primary-facilitator-audit` (a project whose agents may not run `project audit` can leave that target out). Every name it defines starts with `primary-facilitator` or `PRIMARY_FACILITATOR_` |
| `agent-instructions.md` | into the project's agent guidance | What an agent may read (`discover`, `capacity`, `status`, `queue`, `logs`, `benchmark`, `project audit`, `project suggest`), what it must not call (`run`, `wait`, `cancel`), and that 90 to 99 is never about the code. The same split is what a command-blocking hook should allow and deny |
| `okf-node.jsonld` | into the project's knowledge graph, if it has one | One node with edges into this repository's graph |
| *(generated)* | `.primary-facilitator/project.conf` | The manifest: run `primary-facilitator project init` in the project, then describe its stages |

The full procedure, with what to expect at each step: `../docs/runbooks/03-integrate-a-project.md`.

## Integrating a project, in order

1. `primary-facilitator project init`, then edit `.primary-facilitator/project.conf`: one stage per command that verifies
   a commit in a fresh clone, with what it needs (`docs/project-contract.md`).
2. `primary-facilitator project kit` puts the helper, its suite and the make fragment into the
   project (or brings a copy up to date); run the suite, and wrap **one** verify entry point,
   outside your own test lock.
3. `PRIMARY_FACILITATOR_OFFLOAD=off` must behave exactly as before the change. Check that first.
4. `primary-facilitator.sh status`, then run the wrapped command: it says where the stage ran.
5. Add the agent instructions. Wrap further entry points once the first has run for a while.
6. `primary-facilitator project audit` (or `make primary-facilitator-audit`) names what still
   keeps work off the cluster: a stale kit, a level below `all`, a level forced in agent
   settings, and every verification target that starts containers without the helper. Runbook 3
   stage E goes through it.
7. `primary-facilitator project suggest` prints, for each of those targets, the stage to add to
   the manifest and the target's recipe split in two (the target sends, `<target>-here` is what
   the job runs), with what to look at first. It writes nothing; you copy what fits.

## How much goes to the cluster

A level, from nothing to everything. The default is `all`.

| Level | Goes to the cluster |
|---|---|
| `off` | Nothing; the facilitator is never asked |
| `landing` | A run made with the landing priority (`--priority land`) |
| `heavy` | Also the stages marked `stage.<name>.offload = heavy` |
| `busy` | Also every other stage, while this machine is loaded |
| `all` | Every stage; a failure of the cluster itself is followed by a local run |
| `only` | Every stage, the cluster or nothing |

The level is the first of these that is set:

1. `--offload LEVEL` on the call. It overrules everything else; with `all` or `only` it also
   sends a stage marked `never`.
2. `PRIMARY_FACILITATOR_OFFLOAD=LEVEL`, for a session.
3. `PRIMARY_FACILITATOR_MODE`, the earlier switch: `local` is `off`, `auto` is `all`, `cluster`
   is `only`.
4. The level of this machine: `primary-facilitator policy set offload LEVEL` (`default` takes
   it away). For a machine that should behave differently from the others without a variable
   in anyone's settings: a laptop at `off`, a build server at `only`.
5. `offload = LEVEL` in the manifest.

`primary-facilitator policy` prints which of these holds here, and from where.

A stage says in the manifest where it belongs: `stage.<name>.offload = never` (always local: a
check shorter than sending it away), `heavy`, `always` (the cluster at every level but
`off`), or `only`: the cluster or nothing, as level `only` is for every stage. A stage marked
`only` is never run locally because the cluster cannot be used, failed, or the tree has
uncommitted changes; it exits 94 instead. At level `off` it is not run at all, unless
`--offload off` is given on the call: a person asking for a local run gets one, and is told.
A machine with no `primary-facilitator` command runs it locally as before: the manifest ships
to every contributor, and the mark only keeps the stage off machines that have a cluster to
send it to. Mark a stage `only` when running it on the machine that asks would hurt that
machine, such as a browser end-to-end suite on a small laptop. "Loaded" is the one-minute load per core at or above `offload_busy_load` in the
manifest, or `PRIMARY_FACILITATOR_BUSY_LOAD` (default 0.7). `status <stage>` prints what would
happen now and what decided it.

## What the helper guarantees

Each line is a case in `test-primary-facilitator.sh`.

- **Not usable means local.** No `primary-facilitator` on `PATH`, an installation that is not
  usable, or one speaking another contract: the local command runs, with one line saying why.
- **The cluster tests a commit, the local command tests the tree.** With anything uncommitted,
  every level but `only` runs locally and says so, and `only` refuses (exit 94). The same in a linked worktree.
- **A red test is a red test.** A stage that fails on the cluster fails the command with the
  stage's own exit code, 2 and 3 included. It is not re-run locally.
- **A cluster failure is not the stage's.** Exit 90 to 99 from the cluster: below level `only`
  the local command runs instead; at `only` the code is returned and nothing runs locally.
- **Its own codes do not collide with a stage's**: 94 for "not usable" at level `only`, 95 for a
  wrong call.
- **The level is what was set nearest the call.** The call overrules the session, the session
  the manifest; a stage marked `never` leaves only when the call itself says `all` or `only`.
  A local run names what decided it.
- **A stopped helper does not stop the run.** The run id is on the first line it prints; when it
  is interrupted it says the run continues and names `primary-facilitator wait`, `logs` and
  `stop` for it. It does not stop it: a time limit on the caller should not waste the run. (A run
  that still waits for a node an hour after its last follower went is stopped by the primary.)
- **A stopped run is not run elsewhere.** Exit 97, a run stopped by the session that started it,
  is returned at every level with one line saying so: nothing runs locally in its place.
- **`stop` is passed on as it stands**: `primary-facilitator.sh stop <run> [--reason TEXT]
  [--requeue [--size S]] [--dry-run]`, or `stop --mine [--state pending|running] [--older-than
  MIN]`. The primary compares the session (`PRIMARY_FACILITATOR_RUNNER_ID`, else
  `CLAUDE_CODE_SESSION_ID`) and the machine with those that started the run, and refuses any other.
- **Several stages are several helpers.** `run-all` starts one `run` per stage side by side,
  each decided and fallen back on its own, prints `<stage>: passed` or `<stage>: failed (exit N)`
  for each, and exits with the first failing stage's code in the order named. Stages that fall
  back run their local commands at the same time, so the project's own lock inside each local
  command is what keeps them apart. Stopped, it stops its helpers, and each says its run continues.
- **A whole stack is a pipeline.** `pipeline -- <local command>` asks
  `primary-facilitator pipeline request` for this commit and exits with the pipeline's verdict.
  It is decided like a stage named `pipeline` marked heavy. The cluster having no pipeline for
  the project (exit 94), or failing, runs the local command instead, except at level `only`.
  Stopped, the request stays in the primary's queue; `primary-facilitator pipeline wait` or
  `pipeline cancel` follow or stop it.
- **It says what it is**: `version` prints the helper's version and the contract it speaks, for
  a health check to show beside the installed command's.

## Rules for the project that copies it

- **Take your own test lock inside the local command**, not around the helper. Around it, a run
  on the cluster would hold the lock while using none of the machine.
- **Do not let a stage exit with 90 to 99.** They are reserved.
- **Let agents read, not run.** `discover`, `capacity`, `status`, `queue`, `logs`, `benchmark`, `project audit` and `project suggest` only read; `project init` and `project kit` write into the project. `run`,
  `wait` and `cancel` belong to the verify command. `stop` may be allowed to an agent: it reaches
  only the runs its own session started. A hook that lets it through has to let through
  `primary-facilitator stop`, and still refuse `cancel`.
- **macOS.** The helper and its suite are written for bash 3.2 and use nothing beyond POSIX
  `sed`/`grep`. The helper is in use on a macOS client; run the suite there before relying on it.

## Kit versions

The helper says its version (`primary-facilitator.sh version`, `KIT_VERSION` in the file). A copy
is the project's own and is not updated behind its back: `primary-facilitator discover` names
the copy and the version this installation ships (`kit` in `--json`), from 0.2.5 the helper's
`status` says so too, and `primary-facilitator project kit` brings a copy up to date where it
is (a make fragment kept in another directory keeps naming the helper's path). Then run the
copied suite. Every version speaks contract 1.

| Kit | Since | What changed for a project |
|---|---|---|
| 0.2.8 | 2026-12-25 | nothing in the kit itself: its version moves with the package. A copy of 0.2.7 works unchanged |
| 0.2.7 | 2026-12-23 | `stop`: an agent's session stops the runs it started, and no other; exit 97 (a stopped run) is never followed by a local run |
| 0.2.6 | 2026-12-23 | `status` asks the installation once, and not at all when the stage stays local (0.2.5 added a second `discover`, seconds on a client, at level off too); the newer-kit line shows only when `status` asks, and never for an older kit |
| 0.2.5 | 2026-12-11 | `status` says when the installed facilitator ships a newer kit |
| 0.2.4 | 2026-12-10 | `stage.<name>.offload = only`: the cluster or nothing for that stage, no local fallback where a facilitator is installed (exit 94 when it cannot be used) |
| 0.2.3 | 2026-12-06 | a hang-up of the caller ends the run's follower, as a stop does |
| 0.2.2 | 2026-12-06 | a stopped helper ends its follower's whole process group, the log stream with it |
| 0.2.1 | 2026-12-06 | a stopped `run-all` returns at once; `status pipeline` counts a pipeline heavy, as `pipeline` does |
| 0.2.0 | 2026-12-05 | `pipeline -- <local command>`: a commit through one of the project's pipelines |
| 0.1.0 | 2026-11-30 | first version: `run`, `run-all`, offload levels, `status`, `version` |
