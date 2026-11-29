# primary-facilitator

Operate the machines in a home or office lab as one fleet of **AI agent workers** for a software
project, from a single control machine.

Each machine holds a checkout of your project, is signed in to the providers the project needs
(an AI coding agent, the code host, a cloud), and works through the project's own backlog —
claiming a ticket, implementing it, opening a pull request. primary-facilitator starts and
watches those agents, decides which machine takes which kind of work, and gives the operator one
place to see and steer all of them instead of an SSH session per machine.

primary-facilitator provides the control and, later, the environment. **The project provides the
workflow**: what a ticket is, how it is claimed, what "done" means. See
[docs/project-contract.md](docs/project-contract.md).

## Status

Early scaffold. Runnable today: enrolling lab machines over SSH (`make help`). Forming the k3s
test cluster is written but has not been run on real machines yet
([docs/cluster-bootstrap.md](docs/cluster-bootstrap.md)).

| Phase | What | State |
|---|---|---|
| 1 | **Central control** — one control node operates the existing lab machines over SSH + tmux and delegates backlog work to them | designing (proof of concept) |
| 2 | **Docker runner** — reproducible runner containers with a private inner Docker daemon | planned |
| 3 | **k3s / k8s** — runners as pods | planned |

Details: [docs/roadmap.md](docs/roadmap.md).

## Layout

```
docs/               architecture, the project contract, the manual baseline, roadmap
config/             example project profile and fleet inventory; real ones are gitignored
control/            control-node CLI and dispatcher (phase 1)
runners/docker/     Docker runner (phase 2)
runners/k8s/        k3s / k8s runner (phase 3)
Makefile            operator commands, grouped by prefix (`make help`)
scripts/            cluster bootstrap and node-side helpers
```

## Principles

- **Evolve what works.** Phase 1 automates the workflow operators already run by hand; later
  phases replace its parts one at a time.
- **Project-agnostic.** No project is named or assumed here. Everything project-specific lives in
  a profile the operator supplies.
- **Credentials never enter an image or this repository.**
- **The code host is the only shared state.** Nodes do not talk to each other, and the fleet
  keeps working if the control node goes offline.
- **The operator stays in control.** Start, stop, drain, and see what every node is doing, from
  one place.
