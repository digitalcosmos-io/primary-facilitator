# primary-facilitator

Turn the machines of a home or office lab into one **k3s cluster**, and offer its processors
and memory to the **agentic workflow of any software project**: a view of what is free, and the
project's verification stages run as jobs on the lab machines instead of on the machine the
agents work on.

It is an independent package installed on one machine, the **primary**. A project finds it
through one command on `PATH` (`pf`), describes its stages in a small manifest in its own tree,
and keeps working exactly as before on a machine where no facilitator is installed.
**The facilitator provides resources; the project's own workflow orchestrates**: what a ticket
is, how it is claimed and when to verify stay the project's. See
[docs/integration.md](docs/integration.md) and [docs/project-contract.md](docs/project-contract.md).

## Status

Early, and used on one real lab. From `make help` and `pf --help`:

| Part | State |
|---|---|
| Preparing the primary, enrolling lab machines over SSH | done |
| Forming the cluster, the image registry, priorities | done; removing a node or the cluster is written, not yet run for real |
| Registering a project, checking it against the contract | done |
| The runner image and verification stages as jobs, sized by free capacity | done for stages that need no project stack |
| `pf`: discovery, capacity and runs for a project's own workflow | written and tested against a throwaway project |
| A project's full local stack inside a job; the consumer kit; a first real consumer | planned |

Build order and state of every stage: [docs/implementation-plan.md](docs/implementation-plan.md).
The repository as a graph: [okf/](okf/README.md).

## Layout

```
bin/pf              the command a project's own workflow uses to find and use this installation
Makefile            entry point; `make help` lists every command by group
make/               one file per command group: primary.mk, node.mk, cluster.mk, project.mk, image.mk, test.mk, dev.mk
scripts/            what the targets run: primary.sh, node.sh, cluster.sh, project.sh, image.sh, test.sh, lib/ (shared)
config/             templates: cluster.example.conf, project.example.conf, inventory example
config/local/       your real configuration, keys and state — gitignored, never committed
tests/              end-to-end tests against disposable SSH hosts (`make dev-test`)
docs/               the integration design, plans, the project contract, findings from real runs
okf/                this repository as a knowledge graph (JSON-LD); also runners/okf, config/okf
control/            supervisor / dispatcher (planned)
runners/docker/     Docker runner (planned)
runners/image/      the image a test job runs in, and the stage runner inside it
runners/k8s/        cluster manifests: base services, image registry (jobs are generated per run)
```

## Principles

- **Evolve what works.** Each stage leaves the lab working; nothing is replaced before its
  successor has run for real.
- **Project-agnostic.** No project is named or assumed here. Everything project-specific lives in
  a profile the operator supplies.
- **Credentials never enter an image or this repository.**
- **Optional by construction.** A project that uses the facilitator runs unchanged where there
  is none; an answer of "not usable" is a normal answer, not an error.
- **Touch only what it created.** Lab machines run other things; everything this tool writes is
  marked, and a cluster or a setting it did not write is refused, not overwritten.
- **The operator stays in control.** Every command that changes something prints its plan first
  with `DRY_RUN=1`.
