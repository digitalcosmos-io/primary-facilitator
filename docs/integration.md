# Integration — how a project's agentic workflow finds and uses the facilitator

**Status.** Written and tested against a throwaway project (`tests/cli.sh`): the `primary-facilitator` command,
discovery, the manifest and opting out, `capacity`, `run` and the JSON shapes of contract 1,
install and uninstall. `discover`, `capacity` and `run` were also run from a real project's directory: a passing stage,
a failing stage (the stage's own exit code) and a cluster failure (exit 90, verdict
`infrastructure`) all came back as designed.
The consumer kit (`consumer/`) is written and tested against a stub facilitator
(`tests/consumer.sh`). **Not yet done**: any change in a real project. Decided: a project opts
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
     "version": "0.1.0",
     "cluster": {"state": "ready", "nodes": 4, "nodes_ready": 4},
     "capabilities": ["run", "sizes", "priorities", "inner-docker", "source-primary", "source-pushed-ref"],
     "registry": "registry.primary-facilitator.internal",
     "registry_up": true,
     "project": {"name": "example-project", "known": true, "source": "manifest",
                 "enabled": true, "ready": true, "missing": []},
     "usable": true,
     "reason": ""
   }
   ```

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

Everything a consumer may call. Human output on a terminal, `--json` for programs; the JSON
shapes are the contract and change only with its number.

| Command | Answers | Exit |
|---|---|---|
| `primary-facilitator discover` | Presence, contract, cluster state, capabilities, whether this project is ready | 0 usable · 3 not usable (reason in the output) |
| `primary-facilitator capacity` | Per node: allocatable and free. Per stage of this project: sizes, which one a run would get now, how many runs fit at once. For the primary itself: CPUs and memory free for local work. One line of advice: how many runs to start now. | 0 |
| `primary-facilitator run <stage> [--ref R] [--size S] [--priority P] [--detach]` | Submits one stage of one commit; streams the log; with `--json`, one object per event and a final verdict | the stage's own code · 90–93 infrastructure, never a test verdict |
| `primary-facilitator status [--run ID]` · `primary-facilitator logs ID` · `primary-facilitator cancel ID` | Runs of this project | 0 |
| `primary-facilitator doctor` | Is this installation healthy, in one table | 0 · 1 |

Rules of the interface:

- **Infrastructure failures are never test failures.** A commit that could not be fetched, a
  node that died, a run evicted: distinct exit codes and a distinct `verdict` (`lost`,
  `infrastructure`), so a workflow retries or falls back instead of filing a defect.
- **A run tells the stage what it was given** (`PRIMARY_FACILITATOR_SIZE`, `PRIMARY_FACILITATOR_CPUS`,
  `PRIMARY_FACILITATOR_MEMORY_MB`) — today.
- **Nothing in the interface takes a secret.** Secrets are local to the facilitator and reach a
  job as mounted files; a consumer never passes one.
- **Idempotent preparation is hidden behind `run`.** Before every run the runner image is
  checked (a no-op when nothing changed, and what notices a change in the runner itself);
  the namespace and the source service are applied again when the profile or the image changed. `discover` says what is missing
  when the operator must act (a secret file the manifest names, a decision not yet taken).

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
| An executor switch | The project's verify entry points | `local` (today) or `facilitator`: the same command line either runs the gate here or calls `primary-facilitator run` and returns its verdict. Chosen by an environment variable, defaulting to `local` unless `discover` succeeds and the project opts in |
| Size awareness | The stack's limits and the test runners' worker counts | Read the three budget variables when set (`docs/findings/stack-sizing.md`) |
| Capacity awareness | The workflow that fans agents out | Ask `primary-facilitator capacity` how many verifications can run now instead of using a fixed number; the local test lock stops being the limit |
| A graph node | The project's own knowledge graph | One node for "verification executor", with an edge to this repository's graph (`okf/`), so both graphs merge |

A **consumer kit** in this repository (`consumer/`) holds each of these as a
copyable template — a shell helper that does discover-or-fall-back, a make fragment, a
health-check row, an agent instruction file, a graph-node snippet — so a project integrates by
copying text it can read in one sitting, and can delete it just as easily.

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

## What stays out

- The facilitator does not read or write a backlog, open pull requests, or choose work.
- The facilitator does not hold a project's source beyond serving the primary's checkout to jobs.
- A project does not address nodes, namespaces or images. If it has to, the interface is missing
  something and that is a defect here.

## Open decisions

1. **A run's JSON is one final object today**, with the log on standard error; an event per
   line while it runs is still to do.
3. **Credentials for stages that need them**: per project, the operator's decision, recorded
   locally; `discover` reports "not ready: secret X not provided" until then.
5. **Several facilitators** (two labs) or a remote primary: out of scope for contract 1.
6. **Waking powered-off nodes on demand** when a project asks for capacity.
