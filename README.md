# primary-facilitator

Turn the machines of a home or office lab into one **k3s cluster**, and offer its processors
and memory to the **agentic workflow of any software project**: a view of what is free, and the
project's verification stages run as jobs on the lab machines instead of on the machine the
agents work on.

It is an independent package installed on one machine, the **primary**. A project finds it
through one command on `PATH` (`primary-facilitator`), describes its stages in a small manifest in its own tree,
and keeps working exactly as before on a machine where no facilitator is installed.
**The facilitator provides resources; the project's own workflow orchestrates**: what a ticket
is, how it is claimed and when to verify stay the project's. See
[docs/integration.md](docs/integration.md) and [docs/project-contract.md](docs/project-contract.md).

## Status

Early, and used on one real lab. From `make help` and `primary-facilitator --help`:

| Part | State |
|---|---|
| Preparing the primary, enrolling lab machines over SSH | done |
| Forming the cluster, the image registry, priorities | done; taking a machine out (`cluster-leave`) proven, running and switched off; removing the whole cluster (`cluster-destroy`, which takes the registry's images with it) written, not yet run for real |
| Registering a project, checking it against the contract | done |
| The runner image and verification stages as jobs, sized by free capacity | done for stages that need no project stack; a stage cut into shards spreads over machines under one run id |
| A stage that passed for a commit is answered from that run, not run again | done on a lab; a request while the same stage of the commit is running follows that run (written, tested against a scripted cluster) |
| `primary-facilitator`: discovery, capacity and runs for a project's own workflow | done from a real project's directory and from client machines; `queue` says what a waiting run waits behind and when it is expected, `status` what a finished run used beside what it reserved, `wait` answers for a run that is gone |
| The consumer kit: what a project copies to use `primary-facilitator` and fall back to local runs | done: a first project runs its gates through it on the cluster, from the primary and from a second machine; `project kit` keeps its copy current and `project audit` names what still runs locally |
| Pipelines: a project's stack divided among the machines, service by service | done with a demonstration stack; a stack of a project's own images has not run yet |
| A pipeline claimed while it is used; a run that belongs to the primary, with status, wait, logs, cancel and a time limit | written; tested against a cluster that is a script; not yet run on a lab. A queue per project: wait in turn, first free pipeline, one run per commit; asked for with `primary-facilitator pipeline request`, from a client too. For the length of a run the pipeline's nodes take nothing else, and its test jobs stay on them |
| A cache of public images on the primary | done: on a lab, every node and every job's own Docker daemon pull public images through it |
| Measuring machines (survey, benchmark), used when dividing a stack | done; network speed between machines is not measured yet |
| Fan control around work, and a table of real usage (`make cluster-usage`) | done; fans on Apple hardware only, raising them automatically around a run is written |
| Operator machines as clients of the primary, sessions in tmux, moving the primary (`client-*`, `session-*`, `primary-restore`) | clients: run between two machines of a lab. The limit on runs per client, sessions and moving the primary: written, tested over a real SSH connection to a disposable host |
| A first project running its full verification on the cluster | its gates, a suite of shards and its suites that start their own stack of containers (each in the job's own Docker daemon) run on the cluster from two client machines, several commits side by side; its largest suite fits one node at a time and is being cut into shards; its stack divided among nodes (a pipeline) does not run yet |
| A project's stack kept on the cluster to work against (`primary-facilitator stack`) | done on a lab for sessions on the primary; from client machines written (`stack open` carries the ports over the client's own connection), not yet run from a client on a lab |
| This repository's own procedures as workflow graphs (`make dev-workflow`) | done: steps, what fans out, and what stops each loop; the graph gate refuses a loop without a stop |

Build order and state of every stage: [docs/implementation-plan.md](docs/implementation-plan.md).
The repository as a graph: [okf/](okf/README.md).

## Requirements

| Where | Needs |
|---|---|
| The primary (the machine you sit at) | Linux on x86-64 (developed on Ubuntu 24.04), `sudo`, OpenSSH 8.4+, `curl`, `git`, `make`, Python 3, Docker for building images. `make primary-check` tells you what is missing |
| Each lab machine | Linux on x86-64 (run on Ubuntu LTS), a static address on the LAN, an SSH server, a user with `sudo`, internet access for the k3s installer. Nothing else is installed on it |
| A project | A git repository whose verification can be run as commands in a fresh clone (`docs/project-contract.md`) |

## Quick start

Every command prints what it would do with `DRY_RUN=1`. Read **Safety** below first.

```sh
git clone <this repository's URL> primary-facilitator && cd primary-facilitator   # on the primary; keep it, it is the installation

make primary-init                 # local configuration, the fleet key, this machine's address
make primary-check                # is this machine fit to be the primary

make node-add NAME=lab-host-a ADDR=192.0.2.11 SSH_USER=agent    # once per machine
make node-enroll SUDO_RULE=1      # asks the password once, copies the key, lets it install k3s
make node-check                   # one table: is every machine ready

make cluster-init                 # k3s server on this machine (asks for sudo)
make cluster-join                 # k3s agent on every machine
make cluster-registry             # the image registry the nodes pull from
make cluster-status

make primary-install-cli          # puts `primary-facilitator` on PATH (short alias: pf)
cd ~/src/example-project
primary-facilitator project init                   # writes .primary-facilitator/project.conf: describe your stages there, then commit it
primary-facilitator project kit                    # puts the helper and its make fragment into the project, or updates them
primary-facilitator project audit                  # what still keeps this project's work off the cluster
primary-facilitator discover                       # is the facilitator usable for this project
primary-facilitator capacity                       # what is free, and what each stage would get
primary-facilitator benchmark                      # what this project's runs reserved against what they used
primary-facilitator run unit                       # run one stage of the current commit on the cluster
```

`make help` lists every command by group; step-by-step procedures, including what to do when
something is wrong, are in [docs/runbooks/](docs/runbooks/README.md). To undo: `make cluster-destroy` (it also deletes the registry's images;
a cluster formed again needs `make image-build image-push` and `make image-mirror AGAIN=1` per
project, runbook 1), then `make node-forget NODE=…` per machine.

### A second machine you work at

Another machine on the same network, macOS included, uses the cluster without being part of it.
It is a **client**: it needs this repository, Python 3, git and ssh, and nothing of the cluster.

```sh
git clone <this repository's URL> primary-facilitator && cd primary-facilitator   # on that machine
make client-init PRIMARY=agent@192.0.2.10    # on that machine; prints one line
make client-add NAME=… CLIENT_KEY='…'        # that line, run on the primary
make client-check                            # on that machine: the primary answers
```

After that `primary-facilitator run unit` in a project there sends the commit to the primary
and brings the verdict back. The steps, what a client may and may not do, and what to do when
it does not answer: [runbook 8](docs/runbooks/08-operator-machines.md). Do not run
`primary-init` or any `cluster-*` or `node-*` command on a client: they belong on the primary.

## Safety

This is a tool for **a lab you own, on a network you trust, with machines dedicated to it.**
Before you run it, know that it:

- keeps one passphrase-less SSH key that logs in to every enrolled machine;
- with `SUDO_RULE=1`, gives the enrolment user **full passwordless sudo** on a node;
- runs the k3s installer **as root** on every machine;
- runs an image registry on your LAN with **no password**;
- gives stages that start containers a **privileged** Docker daemon.

What each of these means and what the tool never does: [SECURITY.md](SECURITY.md).

## Layout

```
bin/primary-facilitator              the command a project's own workflow uses to find and use this installation
consumer/           what a project copies into its own tree to use it, and to work without it
Makefile, make/     operator commands, one file per group; `make help` lists them
scripts/            what the targets run, one script per group, shared code in lib/
config/             templates: cluster.example.conf, project.example.conf
config/local/       your real configuration, keys and state — gitignored, never committed
runners/image/      the image a test job runs in, and the stage runner inside it
runners/k8s/        cluster manifests: base services, image registry (jobs are generated per run)
terraform/pipeline/ the standing part of a pipeline: a test stack divided among the nodes
website/            the project's website as a single-page application (Quasar, Vue 3)
tests/              end-to-end tests against throwaway hosts and repositories (`make dev-test`)
docs/               the integration design, the plan, the project contract, findings from real runs
okf/                this repository as a knowledge graph (JSON-LD); also runners/okf, config/okf
site/               the project's website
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

## Licence

Apache License 2.0 — see [LICENSE](LICENSE) and [NOTICE](NOTICE). Built and maintained by
[Digital Cosmos](https://digitalcosmos.io). How to contribute: [CONTRIBUTING.md](CONTRIBUTING.md).
