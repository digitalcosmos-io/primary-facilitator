# primary-facilitator — guidance for agents

An independent package that turns physical lab machines into a k3s cluster, from one primary
machine, and offers its resources to the agentic workflow of any project: a view of what is
free, and the project's verification stages run as jobs. It provides resources; the project
orchestrates.
Read `README.md` first, then `docs/integration.md` (what this package is to a project) and
`docs/implementation-plan.md` (what is built). `okf/` is the same repository as a graph.

## Hard rules

1. **Stay project-agnostic.** This repository is intended to become public and to be used by
   other people on other projects. Never write the name of a real project, organisation, person,
   hostname, IP address, account, repository URL or board id into any tracked file, commit
   message, branch name or pull request — including the projects used to develop and test this
   one. Use neutral placeholders: `example-org/example-project`, `runner-01`, `lab-host-a`.
   Findings about a real project belong in the conversation with the operator, not in the tree.
   **One exception, and only this one:** the maintainer's name and site, as they appear in
   `NOTICE`, in the README's licence section and in the website under `site/` and `website/`. It credits who
   builds this; it never appears in code, configuration, examples, findings or the graph.
2. **No credentials in the tree or in an image.** No tokens, keys, OAuth files or `.env` values.
   Profiles with real values live under `config/local/` (gitignored). Images are built without
   secrets; credentials arrive at start as mounts or injected environment.
3. **Project behaviour comes from the profile, never from code here.** If a runner needs to know
   how to claim a ticket or run tests, that is a field in the project profile
   (`config/project.example.conf`) or a hook the project ships — see `docs/project-contract.md`.
   Do not hard-code a workflow.
4. **Never write to a project's backlog directly.** Direction reaches the backlog only through
   an agent session on a node using the project's own commands.
5. **Do not touch other things running on the host.** Lab machines run unrelated containers and
   services. Scope every Docker/Kubernetes operation to resources this tool created (label them
   `primary-facilitator.*`).

## Where things are

| Path | What |
|---|---|
| `docs/runbooks/` | step-by-step procedures for an operator: set up, machines, integrate a project, run, power, troubleshooting |
| `docs/integration.md` | provider and consumer: discovery, the interface, the manifest in the project |
| `okf/`, `runners/okf/`, `config/okf/` | the repository as a knowledge graph (JSON-LD); `okf/README.md` is the map |
| `okf/workflows.jsonld`, `make dev-workflow` | the procedures as graphs of steps: what follows what, what fans out, what stops each loop; `/dd-workflow` walks one |
| `docs/earlier-design/architecture.md` | vocabulary, and the earlier shape (a session on every node) |
| `docs/earlier-design/dispatch-model.md` | how the control node surveys, picks, assigns and lands work |
| `docs/implementation-plan.md` | build order, stage by stage, with the make commands each stage adds and its state |
| `docs/cluster-bootstrap.md` | plan for the `make` commands that enrol lab machines and form the k3s test cluster |
| `site/` | the project's website, earlier single-file version: static files, no build step |
| `website/` | the project's website as a single-page application (Quasar, Vue 3, TypeScript); `website/README.md` has its commands and content rule |
| `make dev-verify` | the whole pipeline of this repository, run locally; there is no hosted one |
| `SECURITY.md`, `CONTRIBUTING.md`, `LICENSE`, `NOTICE` | what the tool does to a machine, how to change it, the licence and the maintainer credit |
| `docs/earlier-design/` | where the project came from; kept for the reasoning, read by nothing |
| `docs/findings/` | dated results of experiments; say what was measured and what is still open |
| `docs/project-contract.md` | what a project must provide to be run |
| `docs/earlier-design/manual-baseline.md` | the hand-run workflow this automates, and what makes it hard to containerise |
| `docs/earlier-design/inventory.example.yaml` | the fleet inventory schema, by example |
| `control/` | placeholder for an optional supervisor |
| `docs/roadmap.md` | the short version of the plan |
| `runners/k8s/` | cluster manifests: `base/` (namespace, priority classes), `registry/` |
| `docs/findings/` → `first-test-jobs.md`, `stack-sizing.md`, `inner-docker-limits.md` | what real runs showed; read before changing how jobs are built or sized |
| `runners/image/` | the test-job image: `Dockerfile` and `run-stage.sh`, the one thing a job runs |
| `runners/docker/` | Docker runner (planned) |
| `terraform/pipeline/` | the only Terraform here: the standing part of a pipeline (namespace, quota, division, node marks); see `docs/findings/pipelines-across-nodes.md` |
| `docs/runbooks/08-operator-machines.md` | clients (operator machines that use the cluster through the primary), their limit on runs, tmux sessions, moving the primary |
| `docs/runbooks/07-pipelines.md`, `docs/findings/pipelines-across-nodes.md` | pipelines: dividing a stack among nodes, the claim on a pipeline in use, a run owned by the primary; the finding's "Open" list is what is not built |
| `consumer/` | the kit a project copies: helper, make fragment, agent instructions, graph node |
| `bin/primary-facilitator` | the command a project's workflow uses (contract 1); Python, standard library only |
| `Makefile`, `make/<group>.mk` | operator commands, one file per group; `make help` lists them |
| `config/project.example.conf` | template of a project profile (`config/local/projects/<name>.conf`) |
| `scripts/<group>.sh`, `scripts/lib/` | what the targets run; shared code in `lib/common.sh` |
| `config/cluster.example.conf` | template of the one local file the operator edits (`config/local/cluster.conf`) |
| `tests/` | end-to-end tests against disposable SSH hosts; `make dev-test` |
| `scripts/` | host-side helpers; POSIX-ish bash, must run on a stock Ubuntu LTS server |

## Conventions

- Nodes: Ubuntu LTS servers reached over SSH with keys. A machine that cannot join the cluster
  (macOS) can still be enrolled with `ROLE=ssh-only`, so anything run on a node over SSH must
  not assume GNU-only tools without checking.
- Every command that changes something supports `DRY_RUN=1` and prints what it would run and where.
- **One name, in full**: `primary-facilitator` in every identifier a project, a machine or the
  cluster sees (command, `.primary-facilitator/`, `PRIMARY_FACILITATOR_*`, namespaces, labels,
  image paths, the graph prefix). Never the bare word `facilitator` and never `pf` in an
  identifier; `pf` exists only as a typing alias of the command. Prose may say "the facilitator".
- Make targets are named `<group>-<action>` (`node-add`, `cluster-join`, `dev-lint`). `make help`
  prints them per group, groups and targets in alphabetical order. A group is one file,
  `make/<group>.mk`, starting with a `#@ <group> <title>` line, backed by `scripts/<group>.sh`.
  No ungrouped targets other than `help`.
- A new operator setting is a `key = value` in `config/cluster.example.conf`, read with
  `setting ENV_NAME key default`; never a new local file to edit.
- Run `make dev-verify` before committing: lint, the knowledge graph and every test, locally.
  **No pipeline runs on the code host**, by the operator's decision: never add a workflow under
  `.github/workflows` (the graph gate fails on one).
- **A new command, a changed default or a new failure met for real updates the runbook** that
  covers it (`docs/runbooks/`), in the same change.
- **Add the graph node in the change that adds the thing**: a make target, a script, a test, a
  top-level directory, a document, a rule. `make dev-okf` names what is missing. A directory
  gets its own `okf/` only when someone can work inside it without the rest.
- The facilitator provides resources and never orchestrates a project: no command here chooses
  work, reads a backlog or assumes a project's workflow (`docs/integration.md`).
- Claude commands kept in this repository (`.claude/commands/`) are named with the prefix `dd-`.
- **A procedure with a fork or a loop is a workflow in the graph** (`okf/workflows.jsonld`), and
  a loop carries its `stop` on one of its steps; the gate refuses one without. Before a
  multi-step task here, print its workflow (`make dev-workflow NAME=…`) and follow it; when a
  `stop` is reached, stop and report, do not go round again.
- Shell scripts: `set -euo pipefail`, pass `shellcheck`, support `--dry-run` where they change a host.
- Keep docs short and current; when a decision in `docs/roadmap.md` → "Open decisions" is made,
  move it into `docs/earlier-design/architecture.md` and delete it from the list.
