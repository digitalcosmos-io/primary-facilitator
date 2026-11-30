# Architecture

> **Read `docs/integration.md` first.** The current design is a package that provides a cluster
> and a view of its resources to a project's own agentic workflow. This document describes the
> earlier shape — the facilitator driving an agent session on every node — which remains a
> possible optional layer; its vocabulary is still used throughout.

## Vocabulary

| Term | Meaning |
|---|---|
| **Operator** | The person who owns the lab and the project. Works from the control node only. |
| **Control node** | The one machine the operator sits at. Runs the `fleet` CLI and the dispatcher. |
| **Node** | A lab machine that does backlog work. In phase 1 a hand-built host; later it hosts runners. |
| **Session** | One agent process on a node, working in the project checkout (phase 1: inside `tmux`). |
| **Runner** | From phase 2: an isolated, reproducible environment (container / pod) that replaces the bare session. |
| **Project** | The repository being worked on. It owns its backlog and its workflow. |
| **Profile** | The operator's description of a project for the facilitator: repo, commands, prompts. |
| **Inventory** | The operator's list of nodes: how to reach them, their capabilities, lanes and roles. |
| **Capability** | Something a node can verify or build (a platform toolchain, a sign-in, enough memory). |
| **Lane** | The subset of backlog work a node may take, derived from its capabilities. |
| **Role** | A duty only one node or session holds at a time, e.g. the one that merges. |
| **Dispatcher** | The control-node logic that assigns lanes, roles and (optionally) individual items. |
| **Provider** | An external service a node signs in to: the AI agent, the code host, a cloud. |
| **Account** | One sign-in at a provider. Nodes may share an account or each have their own; usage limits and API quotas belong to the account. |

## Phase 1 shape

```
control node                                   node (× N)
┌──────────────────────────┐   ssh (keys)     ┌─────────────────────────────────┐
│ fleet CLI                │ ───────────────▶ │ tmux session "primary-facilitator-<project>"     │
│  check / doctor / status │                  │  └ agent CLI in project checkout│
│  start / stop / send     │ ◀─────────────── │ project tooling (gates, claims) │
│  drain / attach / logs   │   pane, records  │ own Docker daemon + local stack │
│ dispatcher               │                  │ own provider sign-ins           │
│ inventory + profile      │                  └───────────────┬─────────────────┘
└────────────┬─────────────┘                                  │
             │            code host (backlog, claims, PRs) ◀──┘
             └──────────────────────────▲ (read: who holds what)
```

- **Nodes never talk to each other.** They coordinate through the code host, as they do today.
- **The control node is not in the data path.** If it goes offline, sessions keep working their
  lane; they just stop receiving new direction.
- **Nothing is installed on a node** beyond what it already has plus `tmux` and an SSH key.
  The control node drives everything over SSH.
- **The control CLI is Python, standard library only**, shelling out to `ssh` and `tmux`.
- **One session per node** by default; the project's local stack and test lock are per host.

## Later shape (phases 2–3)

The node's bare session becomes a runner:

```
runner (container / pod)
├── identity        stable unique name, visible in the project's claims
├── workspace       persistent volume: project checkout + worktrees
├── agent home      persistent volume: agent CLI state and settings
├── credentials     injected at start, read-only where possible
├── toolchain       base image + project-declared tools
├── inner services  the project's local stack, on a private Docker daemon
└── supervisor      bootstrap → preflight → heartbeat loop → report
```

The control node, inventory, lanes, roles and dispatcher are unchanged; the transport moves from
"SSH + tmux" to the container runtime and then the Kubernetes API.

## Responsibilities

| Facilitator | Project |
|---|---|
| Reaching nodes; starting, watching and restarting sessions | What a ticket is and where the backlog lives |
| Knowing what each node can do; assigning lanes and roles | Claiming, so two nodes never take the same item |
| Telling a session what to work on next | Verification gates and merge rules |
| Fleet-wide status, drain and stop | Agent instructions, permissions and guardrails |
| Reporting stale claims and unhealthy nodes | Releasing or taking over a claim |

The facilitator never decides how work is done and never writes to the backlog itself: it asks
an agent session on a node to, through the project's own commands.

## Trust

- The control node holds SSH keys to every node: it is the most sensitive machine in the lab.
- A session runs an agent with broad permissions and no human approving each step. In phase 1
  the boundary is the node itself — use dedicated machines. From phase 2 it is the runner.
- Provider credentials stay on the nodes (phase 1) or are injected into runners (phase 2+).
  They are never stored in this repository or copied to the control node's checkout.
