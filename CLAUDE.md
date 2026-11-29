# primary-facilitator — guidance for agents

Tooling that operates physical lab machines as a fleet of unattended AI agent workers for a
software project, from one control node. Current focus: **phase 1**, central control over
existing hand-built machines via SSH + tmux (`docs/roadmap.md`).
Read `README.md` first, then `docs/architecture.md`.

## Hard rules

1. **Stay project-agnostic.** This repository is intended to become public and to be used by
   other people on other projects. Never write the name of a real project, organisation, person,
   hostname, IP address, account, repository URL or board id into any tracked file, commit
   message, branch name or pull request — including the projects used to develop and test this
   one. Use neutral placeholders: `example-org/example-project`, `runner-01`, `lab-host-a`.
   Findings about a real project belong in the conversation with the operator, not in the tree.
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
| `docs/architecture.md` | vocabulary and the shape of a runner |
| `docs/dispatch-model.md` | how the control node surveys, picks, assigns and lands work |
| `docs/implementation-plan.md` | build order, stage by stage, with the make commands each stage adds and its state |
| `docs/cluster-bootstrap.md` | plan for the `make` commands that enrol lab machines and form the k3s test cluster |
| `docs/findings/` | dated results of experiments; say what was measured and what is still open |
| `docs/project-contract.md` | what a project must provide to be run |
| `docs/manual-baseline.md` | the hand-run workflow this automates, and what makes it hard to containerise |
| `config/inventory.example.yaml` | the fleet inventory schema, by example |
| `control/` | control-node CLI and dispatcher (phase 1) |
| `docs/roadmap.md` | phases and open decisions |
| `runners/k8s/` | cluster manifests: `base/` (namespace, priority classes), `registry/` |
| `docs/findings/` → `first-test-jobs.md`, `stack-sizing.md` | what real runs showed; read before changing how jobs are built or sized |
| `runners/image/` | the test-job image: `Dockerfile` and `run-stage.sh`, the one thing a job runs |
| `runners/docker/` | Docker runner (planned) |
| `Makefile`, `make/<group>.mk` | operator commands, one file per group; `make help` lists them |
| `config/project.example.conf` | template of a project profile (`config/local/projects/<name>.conf`) |
| `scripts/<group>.sh`, `scripts/lib/` | what the targets run; shared code in `lib/common.sh` |
| `config/cluster.example.conf` | template of the one local file the operator edits (`config/local/cluster.conf`) |
| `tests/` | end-to-end tests against disposable SSH hosts; `make dev-test` |
| `scripts/` | host-side helpers; POSIX-ish bash, must run on a stock Ubuntu LTS server |

## Conventions

- Nodes: mostly Ubuntu LTS servers reached over SSH with keys; a macOS node must keep working in
  phase 1. Anything run on a node must not assume GNU-only tools without checking.
- Every command that acts on a node supports `--dry-run` and prints what it would run there.
- Make targets are named `<group>-<action>` (`node-add`, `cluster-join`, `dev-lint`). `make help`
  prints them per group, groups and targets in alphabetical order. A group is one file,
  `make/<group>.mk`, starting with a `#@ <group> <title>` line, backed by `scripts/<group>.sh`.
  No ungrouped targets other than `help`.
- A new operator setting is a `key = value` in `config/cluster.example.conf`, read with
  `setting ENV_NAME key default`; never a new local file to edit.
- Run `make dev-lint` and `make dev-test` before committing a change to `scripts/`.
- Claude commands kept in this repository (`.claude/commands/`) are named with the prefix `dd-`.
- Shell scripts: `set -euo pipefail`, pass `shellcheck`, support `--dry-run` where they change a host.
- Keep docs short and current; when a decision in `docs/roadmap.md` → "Open decisions" is made,
  move it into `docs/architecture.md` and delete it from the list.
