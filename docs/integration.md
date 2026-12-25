# Integration — how a project's agentic workflow finds and uses the facilitator

**Status.** Written and tested against a throwaway project (`tests/cli.sh`): the `primary-facilitator` command,
discovery, the manifest and opting out, `capacity`, `run` and the JSON shapes of contract 1,
install and uninstall. `discover`, `capacity` and `run` were also run from a real project's directory: a passing stage,
a failing stage (the stage's own exit code) and a cluster failure (exit 90, verdict
`infrastructure`) all came back as designed.
The consumer kit (`consumer/`) is written and tested against a stub facilitator
(`tests/consumer.sh`), and in use in a real project: its manifest, the kit's helper on its
verify entry points, its stages run on the cluster from the primary and from two client
machines. Decided: a project opts
in by carrying a manifest (`enabled = 0` opts out again); `primary-facilitator` is Python, standard library only,
over the existing shell scripts. Build order: `docs/implementation-plan.md` → "Integration track".

## The model

Two independent things, and neither ships inside the other:

| | **primary-facilitator** (provider) | **a project** (consumer) |
|---|---|---|
| Is | An installable package on the operator's primary machine | Any repository with an agentic workflow of its own |
| Owns | The cluster, the registry, the runner image mechanics, job submission, the view of free resources | Its backlog, its orchestration, its gates, its stack, when and what to verify |
| Knows about the other | Nothing until a project shows up; then only what that project's manifest declares | Only the facilitator's command and its contract version |
| Works alone | Yes: a cluster with nothing to run | **Yes: without a facilitator it behaves exactly as today** |

Consequences that shape everything below:

- **The provider is not the orchestrator.** The project's own workflow decides what runs; the
  facilitator answers "what is free" and "run this there". The supervisor of stage 8 becomes an
  optional add-on for projects that have no orchestrator, not the centre of the design.
- **The project's description lives in the project.** Today a profile is a file in the
  facilitator's `config/local/projects/`. That makes the facilitator know the project and makes a
  second machine re-describe it. The profile moves into the project's tree as a manifest; only
  what is local to a machine (secrets, quota, where the checkout is) stays with the facilitator.
- **Integration is discovery plus a small interface**, never a code dependency. A project
  vendors nothing from here and imports nothing from here.

## Names

One name, written in full wherever it is stored or read: the command `primary-facilitator`, the
manifest folder `.primary-facilitator/`, the variables `PRIMARY_FACILITATOR_*`, the helper
`primary-facilitator.sh`, the namespaces `primary-facilitator-<project>`. In a project's tree
nothing is called just "facilitator", and nothing is abbreviated. The single short form is
`pf`, a link to the command for typing at a terminal; scripts, manifests, documents and other
projects use the full name. The display name is "Primary Facilitator"; the knowledge graph's
identifiers live under `https://primaryfacilitator.com/kg/`.

## Discovery

A project session — a person, a make target, an agent — must be able to answer "is there a
facilitator here?" in one cheap step, from any worktree, with no configuration.

1. **A command on `PATH`: `primary-facilitator`.** Installed by `make primary-install-cli` as a link in
   `~/.local/bin` to this checkout's `bin/primary-facilitator` (`make primary-uninstall-cli` removes it).
   `command -v primary-facilitator` is the whole test for presence.
2. **`primary-facilitator discover --json`** answers what this installation offers, and exits non-zero when
   nothing usable is there (no cluster, cluster down, all nodes off):

   ```json
   {
     "contract": 1,
     "version": "0.2.6",
     "cluster": {"state": "ready", "nodes": 4, "nodes_ready": 4},
     "capabilities": ["run", "sizes", "priorities", "inner-docker", "source-primary", "source-pushed-ref", "pipeline-request", "benchmark", "queue"],
     "registry": "registry.primary-facilitator.internal",
     "registry_up": true,
     "project": {"name": "example-project", "known": true, "source": "manifest",
                 "enabled": true, "ready": true, "missing": [],
                 "commit": "<sha>", "dirty": false, "commits_from": "primary"},
     "kit": {"shipped": "0.2.6", "project": "0.2.4", "path": "tools/primary-facilitator.sh", "current": false},
     "usable": true,
     "reason": ""
   }
   ```

   `kit` compares the project's committed copy of the helper with the kit this installation
   ships; `current` is false when they differ, and the text answer then says so in one line.
   A copy is the project's own: nothing updates it but `primary-facilitator project kit`.

3. **The project is found from where the command runs**: the git top level of the current
   directory (for a worktree, the repository it belongs to), then the manifest in it. No
   `PROJECT=` argument, no registration step typed by anyone.
4. **A well-known file for tools that cannot run a command**:
   `${XDG_CONFIG_HOME:-~/.config}/primary-facilitator/endpoint.json`, written at install, holding
   the path of the command and the contract number. Reading it never contacts the cluster.

**Degradation is the consumer's first branch, not an error path**: no `primary-facilitator`, a non-zero
`discover`, or a contract number the project does not know → run locally, as today, and say so
in one line.

## The interface (contract 1)

Everything a consumer may call. Human output on a terminal. For a program: `--json` prints the
whole answer, and `--field NAME[,NAME…]` prints just those values, one per line, so that
nothing has to parse JSON (`primary-facilitator discover --field contract,usable,reason`). The
field names and the exit codes are the contract and change only with its number.

| Command | Answers | Exit |
|---|---|---|
| `primary-facilitator discover` | Presence, contract, cluster state, capabilities, whether this project is ready; for the tree it runs in: the commit, whether anything is uncommitted, and where jobs fetch commits from | 0 usable · 94 not usable (the reason is in the answer) |
| `primary-facilitator capacity` | Per node: allocatable and free. Per stage: sizes, which one a run would get now, how many runs can start now (`runs_now`), and the nodes no run of it can ever go to with the cause (`never_on`: `size`, its smallest size is more than the node offers; `primary`, the primary is closed to a stage that starts containers; `label`, it lacks the stage's `node_label`). For the primary itself: CPUs and memory free for local work, and its node name (`primary.node`) when it takes test jobs. `capacity --cpus N --memory M` also answers for a size that is no stage yet (`asked`: `fits_now`, `fits_ever`, `nodes_now`, `nodes_ever`) | 0 · 94 not usable · 95 a wrong call · 96 capacity could not be read |
| `primary-facilitator benchmark [--stage S] [--node N] [--last N]` | Text: per stage, size and node what this project's runs reserved against what they used (runs, median time, CPUs used, peak memory), the sizes that reserve over twice what their runs used, the last runs (15, or `--last N`; only one stage's or node's with `--stage`, `--node`: how to find the id of an older run to read its log), the machines as measured. Kept on the primary and added to by every finished run. Capability `benchmark` | 0 |
| `primary-facilitator run <stage> [--ref R] [--size S] [--priority P] [--detach] [--fresh]` | Submits one stage of one commit and follows it; `--detach` submits and returns the run id. A stage that already passed for this commit, with the same runner image and stage, is answered from that run and nothing is started (`"reused": true` in the answer); while a run of it is still going, the request follows that run; `--fresh` runs it again | the stage's own code · 130 cancelled · 97 stopped |
| `primary-facilitator run --changed` | Runs the stages the project's own `changed_stages` command names for this commit, side by side where they do not need each other; nothing named is "nothing to run" | the first failing stage's code · 0 |
| `primary-facilitator run --stages A,B` | Runs just the named stages, in the order their needs allow; a stage they need that is not named is taken as passed. What a client sends after running `changed_stages` itself | the first failing stage's code · 0 |
| `primary-facilitator wait <run>` | Follows a run submitted earlier to its end; a run already gone from the cluster is answered from what the primary kept (cancel mark, record, log; for a run cut into shards, of each shard), as a follower would have ended it | the stage's own code · 130 cancelled · 97 stopped · 93 no verdict (out of memory, or nothing of the run is kept) |
| `primary-facilitator status [--json]` · `logs <run>` · `cancel <run>` | Runs of this project; the full log of a run, also after it finished. With `--json` each run has `waiting` (`cpu`, `memory`, `cpu,memory`, `other`, or null when it is not pending) and `waiting_on`, the scheduler's own words, so a caller waits on a reason instead of guessing, and who started it: `from` (the machine), `session`, `branch`, `priority` (null when not recorded); a run stopped in the last day is listed as `stopped`; each run that ended has `used`, as the primary recorded it: `cpu_seconds`, `memory_peak_mb` and `throttled_seconds` (time held back by CPU limits; null where not measured) of the runner and the stage's own containers, beside `reserved_cpu_m`, `reserved_mb`, `queued_seconds`, `seconds`, `result` | 0 |
| `primary-facilitator stop <run> [--reason TEXT] [--requeue [--size S]]` · `stop --mine [--state pending\|running] [--older-than MIN]`, each `[--dry-run] [--json]` | Stops a run **this session started**, waiting or running: its job, its pod and every container in it go, and the node's room is free. Only the machine and the session recorded with the run may stop it; anything else is refused with the owner's name, a run with no recorded session and a pipeline's stage included, and no flag overrides that (`cancel` asks nothing and is the operator's). `--requeue` submits the same stage and commit again, at `--size` or by the usual rule, and whoever follows the run follows the new one to its verdict; when the cluster does not accept it, the run is left as it was. `--mine` stops every run of this session that matches. JSON: `stopped` (`run`, `stage`, `was`, `replaced_by`) and `refused` (`run`, `why`). Capability `stop` | 0 · 1 refused, nothing changed · 95 a wrong call |
| `primary-facilitator queue [--json]` | Each run of this project that waits for room (`runs`; `waiting`, how many wait in all): its `position` of all that wait (priority, then age; `of`), how long it has waited and what it asks (`waiting_s`, `cpu_m`, `memory_mb`), who started it (`from`, `session`, `branch`, `priority`), `never_on` (each node it can never go to, and why), `held_back` (each node that could take it and is `out of scheduling` or `not ready`), `behind` (the runs that must end first: `run`, `node`, `running_s`, `left_s`, `overdue` when past its usual time, `queued_ahead` for one that waits ahead of it), `expected_node` and `expected_in_s`, `held_by` when only the node's limit on runs with their own Docker daemon is in the way, an estimate from the usual time of the stage's recorded runs on that node, of the same shard where it has shards. Only reads, so an agent limited to reading may ask it. Capability `queue` | 0 |
| `primary-facilitator pipeline request [--ref R] [--detach] [--json]` | For a project whose test stack is divided among the nodes: this commit through whichever of the project's pipelines is free first. Waits its turn; joins a run or a request of the same commit. Capability `pipeline-request` | the stages' verdict · 96 the stack could not be prepared · 93 the run's time limit · 130 cancelled · 94 no pipeline for this project here |
| `primary-facilitator pipeline status` · `wait [--ref R]` · `cancel [--ref R]`, each `[--json]` | Who holds the project's pipelines and what waits (`pipelines`, `waiting`); follow the run or request of a commit; stop it (a client only what it asked for). With `--json`, `request`, `wait` and `cancel` give one object: `verdict` (passed, failed, cancelled, submitted, not-usable, infrastructure) and `exit_code` | 0 · the run's code · 0 |
| `primary-facilitator project suggest [--json]` | Read-only: for each verification target that starts containers without the helper, the stage to add to the manifest and the target's recipe split in two (the target sends, `<target>-here` is what the job runs) | 0 |
| `primary-facilitator stack up [--ref R]` · `status` · `logs [SERVICE]` · `exec SERVICE -- CMD` · `open` · `down` · `prune` | The project's stack kept on the cluster to work against (`docs/stacks-for-clients.md`); `open` puts its ports on localhost, from a client over the client's own connection; `prune` (on the primary) removes stacks unused for longer than their `stack.idle_hours` | 0 |
| `primary-facilitator project init` · `project kit [--dir D] [--mk-dir M] [--dry-run]` | Writes the manifest template into the project; puts this installation's consumer kit there, or brings a copy up to date in place (the make fragment where the project keeps it; `--mk-dir` only to put it apart from the helper the first time) | 0 |
| `primary-facilitator policy [--json]` · `policy set offload LEVEL\|default` · `policy get offload` | What decides where this project's stages run on this machine and from where (a call, the session, this machine, the manifest, the default); sets or removes this machine's own level, kept under `config/local/state/policy/`; prints it for the helper. Contacts no cluster | 0 · 95 an unknown level |
| `primary-facilitator project audit [--json]` | Read-only: what still keeps this project's work off the cluster. The manifest and its level, the stages and which start containers, the kit's copies against this installation's, every verification target that starts containers without the helper, a level forced in agent settings | 0 · 1 something missing (a `MISS` row; `WARN` rows exit 0) |
| `primary-facilitator client init <user>@<host>` · `client check` · `client leave` | On an operator machine: become a client of a primary elsewhere; `discover`, `capacity`, `run`, `status`, `queue`, `logs`, `cancel`, `stop`, `wait`, `pipeline`, `benchmark` and `stack` are then answered there, `policy` and `project …` stay on the client, and `doctor` becomes `client check` (`runbooks/08-operator-machines.md`) | 0 |
| `primary-facilitator version` · `doctor` | The installation and its contract number; its health | 0 · 1 · 94 not usable |
| `primary-facilitator kubectl ARGS…` | On the primary: kubectl on this installation's cluster only, whatever other contexts the machine holds | kubectl's |

**Exit codes 90 to 99 are reserved**: they are never a verdict on the code under test, and a
stage's own command should not use them.

| Code | Meaning |
|---|---|
| 90 | The commit could not be fetched |
| 91 | Bad job input: a secret file not mounted, a setting that is not what it should be, a stage without a command or a usable size |
| 92 | The job's Docker daemon did not start |
| 93 | The run ended without a verdict: out of memory, over the time limit, image not pullable, node lost |
| 94 | No usable facilitator here (`discover`, and every command that needs one) |
| 95 | The command was used wrongly, or names a stage or a run there cannot be |
| 96 | The run never became a job: the project could not be prepared on the cluster, no node can take the stage's size, or the cluster refused it. Nothing of the run is left there |
| 97 | The run was stopped: by the session that started it (`stop`), or by the primary because it still waited and nobody had followed it for `abandoned_minutes`, or for `replaced_minutes` with a newer commit of its branch being tested instead |

97 is not a reason to run the stage again elsewhere, and the helper of kit 0.2.7 does not. It is
new in 0.2.7 within the band that was always reserved, so the contract stays 1.

130 is a run that `cancel` stopped, whoever asked: not a verdict either, and not a reason to run the
stage again elsewhere. Its followers say who cancelled it, and the record keeps it apart from the
stage's runs.

Every other code, 1 to 89 included, is the stage's own: a gate that exits 2 for "could not
run" or 3 for a refusal comes back as 2 or 3.

Rules of the interface:

- **A run tests a commit, never a working tree.** `run` resolves the tree it is started in to
  its commit and says so when something there is uncommitted. A verify command that would
  otherwise test the working tree must not send a stage to the cluster while the tree is dirty;
  the consumer helper enforces exactly that.
- **A linked worktree is tested as itself.** `run` from a worktree takes that worktree's commit,
  not the main checkout's. With `pipeline_source = primary` the job fetches it from the primary's
  repository, which holds the commits of every worktree, so it does not have to be pushed. With
  `pipeline_source = pushed-ref` only a pushed commit can be fetched; an unpushed one ends as
  exit 90. `discover --field project.commits_from` says which applies.
- **A job's clone does not outlive its stage.** The clone and every secret file placed in it are
  removed when the stage ends, after a pass and after a failure. A stage that is killed
  outright (out of memory, over its time limit) cannot clean up; the facilitator then deletes
  the whole pod at once. `cancel` and `stop` delete the pod. A finished run's pod, by then without its
  clone, is deleted a day later (`run_ttl_hours`); what the job's own Docker daemon held goes
  with the pod. No clone is ever reused by another job.
- **Running out of memory is about the size.** A stage killed for memory is submitted once
  more at its next size up, unless the size was named or there is none larger; only then does
  the run end as 93.
- **Infrastructure failures are never test failures.** The codes above and a distinct
  `verdict` (`infrastructure`), so a workflow retries or falls back instead of filing a defect.
- **A run that is being followed survives its follower.** If the command that follows a run is
  stopped, the run continues; `wait`, `logs` and `stop` reach it by its id, which is printed
  at submission. One exception: a run that **still waits for a node** and that nobody has followed
  for `abandoned_minutes` (60; 0 is never) is stopped by the primary, 97; for `replaced_minutes` (10) when the same machine
  has a live run of the same stage and branch for a newer commit that contains it. A run that has started is
  never stopped for that, nor one submitted with `--detach` that nobody ever followed.
- **A run belongs to the session that started it.** The session is `PRIMARY_FACILITATOR_RUNNER_ID`,
  else `CLAUDE_CODE_SESSION_ID`, as the caller has it; the machine is what the client's key says.
  The first is the caller's word: this keeps sessions that go by the rules out of each other's
  runs, and is no protection against one that sets another's name. A run another session joined
  still belongs to the one that started it, and stopping it ends both followers with 97.
- **A job's own Docker daemon can pull from the cluster registry.** Images the operator
  mirrored there for a project (`make image-mirror`) are at `$PRIMARY_FACILITATOR_REGISTRY/
  primary-facilitator/<project>/<name:tag>` inside a job, so a stage pulls its stack's images
  instead of building them or fetching them from outside.
- **A run tells the stage what it was given** (`PRIMARY_FACILITATOR_SIZE`, `PRIMARY_FACILITATOR_CPUS`,
  `PRIMARY_FACILITATOR_MEMORY_MB`).
- **Nothing in the interface takes a secret.** Secrets are local to the facilitator and reach a
  job as mounted files; a consumer never passes one.
- **Idempotent preparation is hidden behind `run`.** Before every run the runner image is
  checked (a no-op when nothing changed, and what notices a change in the runner itself);
  the namespace and the source service are applied again when the profile or the image changed.

## The manifest (in the project)

`.primary-facilitator/project.conf` at the project's root: the profile of today
(`config/project.example.conf`) minus everything local. Same `key = value` format.

| Lives in the project's manifest | Stays local to the facilitator |
|---|---|
| Name, stages with commands, sizes, `needs`, `inner_docker`, node labels | Where the checkout is on this machine (found, not written) |
| Image base, packages, setup script (a path in the project) | Quota for this project on this cluster |
| **Names** of the secret files a stage needs, and their targets | The secret files themselves, and the decision to load them |
| Pipeline source preference, timeout, fetch depth | The cluster, registry and node configuration |
| Contract number the manifest was written for | |

A manifest is a statement by the project and is reviewed like any other change there. The
facilitator treats it as untrusted input: it names commands the project already runs, and
`primary-facilitator` never executes anything from it outside a job.

## What a project adds (the consumer side)

Small, and each piece is useful on its own. `docs/project-contract.md` remains the full list of
what makes a project runnable; this is the wiring.

| Piece | Where in the project | Does |
|---|---|---|
| The manifest | `.primary-facilitator/project.conf` | Declares stages and sizes once |
| A presence check | The project's health check | One optional row: facilitator present, contract, cluster state |
| An executor switch | The project's verify entry points | An offload level, `off`, `landing`, `heavy`, `busy`, `all` (default) or `only`: the same command line runs the stage on the cluster or runs the local command and returns its verdict. The project sets it in the manifest (`offload`, and per stage `stage.<name>.offload = never \| heavy \| always \| only`, the last for a stage that must never fall back on the machine that asks), a machine with `primary-facilitator policy set offload`, a session with `PRIMARY_FACILITATOR_OFFLOAD`, one call with `--offload`, which overrules the rest. With uncommitted changes a stage stays local, because the cluster would test the commit and not the tree |
| Size awareness | The stack's limits and the test runners' worker counts | Read the three budget variables when set (`docs/findings/stack-sizing.md`) |
| Capacity awareness | The workflow that fans agents out | Ask `primary-facilitator capacity` how many verifications can run now instead of using a fixed number; the local test lock stops being the limit |
| A graph node | The project's own knowledge graph | One node for "verification executor", with an edge to this repository's graph (`okf/`), so both graphs merge |

A **consumer kit** in this repository (`consumer/`) holds each of these as a
copyable template — a shell helper that does discover-or-fall-back, a make fragment, a
health-check row, an agent instruction file, a graph-node snippet — so a project integrates by
copying text it can read in one sitting, and can delete it just as easily.
`primary-facilitator project kit` does the copying and later the updating;
`primary-facilitator project audit` says what is still missing, and belongs in the project's own
health check or machine setup (`runbooks/03-integrate-a-project.md`, stage E).

## Lifecycle of one verification, integrated

```
agent in a worktree          project's verify entry point      primary-facilitator            cluster
  finishes a change ───────▶ executor = facilitator?
                              │ no ─▶ run the gate here (today)
                              │ yes
                              ├──── primary-facilitator capacity ─────────────────────▶ free now: 2 runs, size large
                              ├──── which segments did this branch change? (the project's own listing)
                              ├──── primary-facilitator run <stage> --ref HEAD ───────▶ ensure project, pick size ──▶ job on a node
                              │                                         stream log ◀──────────────── stage runs
                              ◀──── verdict + exit code ──────────────┘
  reads the verdict, as it would have read the local one
```

The agent's instructions do not change: it still runs the project's verify command. That is
what "fully autonomous from the original project" means here — the workflow is the project's,
and the cluster is where its commands happen to execute.

## A stack larger than one machine

A stage is one pod on one node. A project whose test stack needs more than a machine has
declares its services in the profile and ships the stack as cluster manifests; the operator
divides the services among the nodes of their lab as a **pipeline**
([runbook 7](runbooks/07-pipelines.md)). The project still decides what the stack is and what
the tests are; the facilitator decides nothing but where there is room.

A pipeline tests one commit at a time. Whoever uses it holds a claim that says who asked, for
which commit, since when and at which step. A request that names the project and a commit
(`make pipeline-request`) waits its turn for the first free pipeline and joins a run or a
request of the same commit, so several operators asking get one run per commit. The run
belongs to the primary and goes on when the terminal that asked for it is gone.

A project's workflow asks with `primary-facilitator pipeline request`, on the primary or on an
operator machine that is a client (the commit travels with the request, as for `run`). The
command is an addition to contract 1, announced by the capability `pipeline-request`; with no
pipeline for the project it answers 94, so a workflow falls back as for any other command.
The consumer kit's helper asks through `primary-facilitator.sh pipeline -- <local command>` (kit
0.2.0) and runs the local command when no pipeline can be used.

## What stays out

- The facilitator does not read or write a backlog, open pull requests, or choose work.
- The facilitator does not hold a project's source beyond serving the primary's checkout to jobs.
- A project does not address nodes, namespaces or images. If it has to, the interface is missing
  something and that is a defect here.

## Open decisions

1. **A run's JSON is one final object today**, with the log on standard error; an event per
   line while it runs is still to do.
3. **Credentials for stages that need them**: per project, the operator's decision, recorded
   locally (`secret_file.*` in the local overlay, mounted into the job). Not built: `discover`
   saying "not ready: secret X not provided"; today a stage without its secret fails on its own.
5. **Several facilitators** (two labs) or a remote primary: out of scope for contract 1.
6. **Waking powered-off nodes on demand** when a project asks for capacity.
