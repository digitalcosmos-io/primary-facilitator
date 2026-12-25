# Runbook 3 — Integrate a project

What has to happen **in a project's own repository** so that its verification runs on the
cluster, in the order that gives a result soonest. Every step is a change to that project and
goes through its own review process. Background: `../integration.md`, `../project-contract.md`,
`../findings/stack-sizing.md`.

The rule the whole runbook serves: **the project must keep working, unchanged, on a machine
with no facilitator.**

## Stage A — the stages that need no stack (small)

Verification that runs in a fresh clone with nothing started: linters, static checks, a
project's own gate scripts.

| # | Do | Check |
|---|---|---|
| A1 | In the project: `primary-facilitator project init` | `.primary-facilitator/project.conf` exists, with this project's name and address. Jobs fetch the commit from the primary (`pipeline_source = primary`), so nothing has to be pushed |
| A2 | Edit it: one `stage.<name>.command` per command, with `cpus` and `memory` (start small: these stages use little memory and as many CPUs as they are given) | `primary-facilitator discover` says `usable` |
| A3 | `primary-facilitator capacity` | each stage shows a size and "N run(s) fit now" |
| A4 | `primary-facilitator run <stage>` from a committed tree | the log streams; the exit code is the stage's. A stage's command should not exit with 90 to 99: those are reserved |
| A5 | Copy `consumer/primary-facilitator.sh`, its suite `test-primary-facilitator.sh` and `primary-facilitator.mk` into the project, run the suite, and wrap **one** verify entry point. **Wrap outside the project's own test lock**: the local command after `--` takes the lock, the helper does not | with `PRIMARY_FACILITATOR_OFFLOAD=off` it behaves exactly as before; without it, a committed tree prints `[primary-facilitator] <stage>: run <id> on the cluster` and a tree with uncommitted changes prints `running locally (uncommitted changes…)` |
| A6 | Add `consumer/agent-instructions.md` to the project's agent guidance. If the project blocks commands by a hook, allow the wrapped command | an agent session runs the verify command and reads the verdict as usual |
| A7 | Decide how much leaves the machine: `offload = off \| landing \| heavy \| busy \| all \| only` in the manifest (default `all`), and per stage `stage.<name>.offload = never \| heavy \| always \| only` (`only`: the cluster or nothing, for a stage too heavy for the machine it would fall back on). For a session: `PRIMARY_FACILITATOR_OFFLOAD=<level>`. For one call: `--offload <level>` on the helper, which overrules the rest (`consumer/README.md`) | `primary-facilitator.sh status <stage>` prints `cluster`, `local (…)` or `not run (…)` with what decided it; a local run prints the same reason |

**Expect some checks to fail in a job that pass on your machine.** A job has one commit of the
repository (more with `fetch_depth`), only the other branches you name in `fetch_refs`, and no
signed-in code-host command. Checks that compare with the trunk, read commit authors or call the code
host belong in a stage that stays local. Split the stage rather than weaken the check:

```
stage.gates.command = make verify-offline      # everything a fresh clone can judge
fetch_depth = 0                                 # when a stage reads history
fetch_refs = main                               # when a stage compares with the trunk: origin/main
```

A job also has a neutral git identity (`primary-facilitator job`), so commands that commit or
tag inside a test fixture work; it is not the author of anything real. A check that the
author of the project's own commits is a particular person is not satisfied by it and stays
in the local stage.

`fetch_refs` takes a pattern (`*` for every branch, `release/*`). It costs a fetch of everything
it matches on every run, so a check that reads every open branch is usually better left in
the local stage than paid for by every stage.

Measured on a first project: of 122 gate checks, 112 passed in a job with full history; the
other 10 needed refs, identity or the code host, or were not yet explained.

### Why the lock goes inside

A project that allows one local test run at a time usually takes a host-wide lock in its verify
command. If that lock is taken around the helper, a stage running on the cluster holds it for
the whole job, and every other session on the machine queues behind a run that is not using the
machine. Inside the local command, only a run that really is local takes it — including the
fallback after a cluster failure.

### An agent with a time limit

A command an agent starts may be cut off after some minutes. The run is not: its id is on the
first `[primary-facilitator]` line, and `primary-facilitator wait <id>` follows it to the same
verdict. A project whose agents are limited this way lets its verify command, not the agent,
decide how to wait.

## Stage B — sizes (medium)

Without this, the cluster runs a suite no faster than a laptop does.

| # | Do | Check |
|---|---|---|
| B1 | Make the limits of the project's local services and the worker counts of its test runners follow **one** input, with today's values as the default | nothing changes for a developer who sets nothing |
| B2 | When `PRIMARY_FACILITATOR_CPUS` and `PRIMARY_FACILITATOR_MEMORY_MB` are set, derive the values from them | a job logs the worker count it chose |
| B3 | Declare sizes per stage: `stage.<name>.size.small.cpus / .memory`, `…size.large…`. **The smallest size decides which nodes the stage can use at all**: make it fit the smallest node when the stage can run in that much | `primary-facilitator capacity` shows which size a run would get, and prints no `<stage> never runs on <node>` line for a size reason |
| B4 | Add a check that no size has more workers than CPUs | it fails on a deliberately wrong size |
| B5 | **One stage on one node is about as fast as a laptop.** To use several nodes, cut it: `stage.<name>.shards = N`, and have the stage's command run only its part when `PRIMARY_FACILITATOR_SHARDS` > 1 (shard `PRIMARY_FACILITATOR_SHARD`, from 1). The shards prefer different nodes; the run keeps one id, and `wait <id>` passes only when every shard passes | `primary-facilitator status` shows `<id>-s1`, `-s2` … on different nodes; a deliberately failing check in one shard fails the run |

## Stage C — suites that need the project's stack (large)

| # | Do | Check |
|---|---|---|
| C1 | A **test composition** of the stack: only the services a stage needs, no development servers or admin tools | it starts on a developer machine with one command |
| C1a | **Check it fits one node** before it is a stage: add up the limits of the composition's containers and ask `primary-facilitator capacity --cpus <sum> --memory <sum>` | the `(asked)` line names the nodes that can hold it now and when free; "no node can ever hold it" means a pipeline (runbook 7), not a stage |
| C2 | It starts **without a terminal, in a fresh clone** | run it in an empty directory, as a different user |
| C3 | Mark the stage `stage.<name>.inner_docker = 1` | the job log shows `Docker daemon ready`, then the stack coming up |
| C3c | **Keep the package managers' caches on the nodes** instead of downloading every dependency in every job: `stage.<name>.cache = /home/runner/.npm /home/runner/.cache/composer` (the paths your stage's tools use). The stage still installs (`npm ci`, `composer install`); it reads from the cache. A run on a node the stage has not used yet starts empty. With `inner_docker` the same paths are in the job's Docker daemon, so a container the stage starts can mount them (`-v /home/runner/.npm:/root/.npm`); what it leaves there is handed back to the runner's user at the start of the next run. Not `node_modules` or `vendor/`: a cache is shared by runs of the stage on that node, also at the same moment | the second run of the stage on a node installs in a fraction of the first one's time; on the node, `/var/lib/primary-facilitator/cache/<project>/<stage>/` |
| C3b | **Limit the stack's containers to the daemon's share, not to literals.** The job's own Docker daemon has the size less a fifth, and the job is told how much: `PRIMARY_FACILITATOR_DOCKER_CPUS` and `PRIMARY_FACILITATOR_DOCKER_MEMORY_MB`. What the containers are limited to must add up to no more, and the suite's worker count should follow the same number: the daemon's share is a real limit, and a stack over it is killed for memory. A stage that takes longer than the project's `timeout_minutes` (it builds an image, it is a long suite) gets its own: `stage.<name>.timeout_minutes` | a run at each size: `primary-facilitator benchmark` shows the stage using what it reserved; a run that ends 93 `out of memory` had limits that added up to more than the share |
| C3a | **Put the stack's images in the cluster registry** instead of building them in every job: on the primary, `make image-mirror IMAGE=<image> AS=<name:tag>` for each; each is written down, and `make image-mirror AGAIN=1` puts them all back after the cluster was formed again, which empties the registry. In the job, pull `$PRIMARY_FACILITATOR_REGISTRY/primary-facilitator/<project>/<name:tag>` and tag it as the name the stack expects, before bringing the stack up | the job log shows the pull from the registry's address, not a build |
| C4 | **Decide, per file, which gitignored inputs the stage needs**, and provide test values, not production-shaped ones. Name them in the manifest (`secret_file.<id>.target`); put the files in the facilitator's `config/local/secrets/<project>/`. A file only one stage needs (a model, a key) gets `secret_file.<id>.stages = <stage>`: other stages' jobs neither mount nor see it | `make project-check` lists each as `ok`; nothing appears in any log |
| C5 | Run one suite end to end, the smallest first | `primary-facilitator run <stage>` returns the suite's own verdict |
| C6 | Remove the project's host-wide test lock from the path a job takes, or confirm it is harmless there | two runs of the stage execute at once on two machines |

C4 is the operator's decision and nobody else's: whatever is named there is copied to every
machine that runs a job of the project. All of a project's files go into **one** Secret in its
namespace, which holds at most **1 MiB in total**. A file that can be made from a tracked
template with test values (an `.env` for tests) is better generated by the stage itself.

### A stage with a stack, and a stage with a browser

What a job is not, and what a stack written for a developer machine usually assumes:

| A developer machine has | A job has instead |
|---|---|
| A stack already up, tests run inside its containers (`docker exec`) | Nothing running: the stage starts what it needs and leaves when it ends |
| An external Docker network, fixed addresses, a server started on the host | The job's own daemon; the runner and that daemon share one network namespace, so a published port is on `localhost` for the stage's own shell |
| A local proxy with names like `app.example.local` and a local CA | No resolver for them: give the proxy service network aliases for those names in the test composition and run the browser in a container on that network; ignore HTTPS errors in the test mode or have the stack make its CA at start |
| Images built once and kept | No layer survives a job: pull from the cluster registry (C3a) |
| Files under `.gitignore` | Only what C4 places |

- **A browser** runs in its own container in the job's daemon, from the browser test tool's
  official image at the version the project pins; it brings the browser and its libraries.
  Nothing goes into the runner image. A suite that needs a browser in the runner itself installs
  it with `image_setup` (the image is rebuilt once, then reused).
- **Images of the commit, built once**: a stage (`images`) that builds them and pushes
  `$PRIMARY_FACILITATOR_REGISTRY/primary-facilitator/<project>/<image>:$PRIMARY_FACILITATOR_REF`,
  and the stack stages `needs = images`. A later request for the same commit reuses the passed
  `images` verdict, so the images are built once per commit. A push from a job has not been
  run on a lab yet. The operator removes the tags of old commits with `make
  image-prune-commits` (runbook 5).
- **Long suites**: `stage.<name>.shards` (the browser tool's own shard option takes
  `$PRIMARY_FACILITATOR_SHARD/$PRIMARY_FACILITATOR_SHARDS`) and `stage.<name>.timeout_minutes`.
- **Several stages from one verify command**: the kit's `primary-facilitator.sh run-all <stage>
  '<local command>' …` runs them side by side, one verdict line each.

## Stage D — what changed, not everything

When the project can list what a commit touches, run only those stages.

| # | Do | Check |
|---|---|---|
| D1 | Declare one stage per independent part of the project in the manifest | `primary-facilitator capacity` lists them |
| D2 | Give the manifest a `changed_stages` command: run in the tree, it prints the names of the stages the current commit needs, one per line, and nothing when none is needed. It is the project's own listing, in the manifest's stage names | run it by hand in a worktree with a change |
| D2a | Read `primary-facilitator benchmark` after the first runs and correct the sizes; give a stage that waits on one core or on disk `stage.<name>.prefers = cpu` or `disk` | the summary shows reserved close to used; the stage lands on the node measured fastest when it is free. For a stage that starts containers, used is the runner's plus the containers' (sampled once a second from the job's Docker daemon, so short peaks can be missed); a run recorded before this was only the runner's, and the summary says so |
| D3 | `primary-facilitator run --changed` | only those stages are submitted; the ones that do not need each other run side by side; with nothing printed it says "nothing to run" and succeeds |

A stage that another needs but that the commit did not touch is taken as passed: the listing
decides what runs.

## Stage E — the cluster whenever it is available

The aim: every verification that needs containers or many cores goes to the cluster when one is
usable, and runs exactly as before when it is not. A project gets there by wrapping its entry
points, not by a setting on each machine. Run these in the project, on any machine that has
the command (the primary or a client).

| # | Do | Check |
|---|---|---|
| E1 | `primary-facilitator project audit` | one row per piece: the manifest and its level, the stages and which start containers, the kit's copies against this installation's, every verification target that starts containers without the helper, a level forced in agent settings, the agent instructions, the cluster now, and every node no size of a stage fits (`node left idle`: runs of that stage wait while the node has nothing to do). Exit 1 while something is `MISS` |
| E2 | `primary-facilitator project kit` (`--dry-run` first; `--mk-dir <dir>` the first time, when the make fragments live apart from the helper — an update finds the fragment where it is) | the kit is added or brought up to this installation's in place; a fragment kept apart from the helper differs from the kit's by the one line that names the helper, and E1 reads it as current; run the copied `test-primary-facilitator.sh` and commit it |
| E3 | `offload = all` in the manifest (the default) | E1 shows `ok offload all`. `all` is "the cluster first, the local command when it is not usable"; `only` is "the cluster or fail" |
| E4 | For each target E1 names under `starts containers here` that verifies a commit: a stage with `inner_docker = 1` (stage C), and the target's recipe becomes `$(call on-primary-facilitator,<stage>,<the recipe as it was>)`. `primary-facilitator project suggest` prints both for every such target, the recipe moved to `<target>-here` so the stage's command and the local fallback run the same thing, and a `look first` line for what behaves differently in a job: a `docker exec` into a container the recipe does not start, this machine's addresses, its own container limits, an environment file. It writes nothing. The local command keeps the project's own test lock; the call has none around it | the row is gone from E1; with the cluster off the target runs as before and says why |
| E5 | Remove every `PRIMARY_FACILITATOR_*` from agent settings (`.claude/settings*.json`, the user's own); keep the environment for a deliberate one-off | E1 shows no `forced in settings` |
| E6 | Agents commit before they verify: an uncommitted tree always runs locally | the project's agent workflow commits, then runs the wrapped target |
| E7 | Call `primary-facilitator project audit` from the project's own machine-setup or doctor target (or include the kit's fragment, which adds `make primary-facilitator-audit`) | a new machine, or a new copy of the kit, is checked the day it starts |

Targets that only start a development stack, or that are not verification, are not listed and
stay local. A target E1 lists that must stay local (it needs this machine's hardware, a display,
a signed-in tool): leave it, and say why in a comment next to it.

## Stage F — keep the integration current

Once a project runs on the cluster, the facilitator keeps changing and the project's own copy of
the kit and its sizes do not follow by themselves. Every check below only reads, so an agent
limited to reading may run it.

| # | Do | Check |
|---|---|---|
| F1 | `primary-facilitator discover`: a `kit:` line says the project's copy of the helper is behind the kit this installation ships (`kit` in `--json`; the helper's `status` says it too from kit 0.2.5). Then `primary-facilitator project kit` (`--dry-run` first), the copied suite, and the changelog's *Consuming projects* notes and the kit README's **Kit versions** for what changed | `discover --field kit.current` prints `true` |
| F2 | Size stages from what they used: `primary-facilitator status --json` gives each finished run's `used` (CPU seconds, memory peak, `throttled_seconds`), `primary-facilitator benchmark` the same per stage, size and node. Change `stage.<name>.size.*` in the manifest, as a change of the project | reserved close to used; `throttled_seconds` near 0 (above it, the stage's containers have too few CPUs for what they do) |
| F3 | When runs wait: `primary-facilitator queue` says each one's place, what it waits behind and for about how long, and the nodes it can never go to with why. A node no size fits (`too small`) stands idle while they wait: a smaller size, or `stage.<name>.shards` with `on_shard_failure = stop`, puts it to use | fewer runs wait; `queue` names no `too small` node for the stage |
| F4 | Images a stage builds in every run (bases, tools): the operator puts them in the cluster registry once (`make image-mirror IMAGE=… AS=<name:tag> PROJECT=…`), and the stage pulls `$PRIMARY_FACILITATOR_REGISTRY/primary-facilitator/<project>/<name:tag>` before building. They are written down, and `make image-mirror AGAIN=1` puts them back after the cluster is formed again | the job's log shows the pull, not a build |
| F5 | A stage too heavy for the machine that asks: `stage.<name>.offload = only` (kit 0.2.4 and later), the cluster or nothing; a person can still ask `--offload off` on one call | `primary-facilitator.sh status <stage>` says `not run (…)` with the cluster down |
| F6 | Databases a stage starts in its job keep nothing past the run: turn their syncing off (Postgres: `fsync=off`, and `--no-sync` for initdb). A job's disk is shared with every other run on the node, and a database waiting on it can hang a run for minutes (`docs/findings/a-primary-disk-under-builds.md`) | the stack's bring-up time in the job's log stays the same on every node |

## What is still missing on the facilitator's side

- Stage sizes are not set from what runs used: `primary-facilitator benchmark` names a size that
  reserves far more than its runs used, `status --json` gives each finished run's `used`
  (CPU seconds, memory peak, time held back by CPU limits), and the manifest stays the project's
  to change.
- A stack the cluster keeps running for a client's own work: built for sessions on the primary
  (`primary-facilitator stack`, runbook 4); from a client machine written, not yet run on a lab.
