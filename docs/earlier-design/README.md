# The earlier design

Kept for the reasoning, not as a plan. The project started as a control node that would start
and steer an AI agent session on every lab machine over SSH and tmux, and assign backlog work
to them. Real runs showed that verification, not agent capacity, was the bottleneck, and that a
project's own workflow already does the orchestrating. The design became a package that
provides a cluster and a view of its resources (`../integration.md`).

| File | What it holds |
|---|---|
| `architecture.md` | Vocabulary (operator, node, session, lane, role) and the shape of "a session on every node" |
| `dispatch-model.md` | The survey / pick / assign / collect pattern for an orchestrator, and account limits |
| `manual-baseline.md` | The hand-run workflow that was the starting point, and what resists containerisation |
| `finding-headless-assignment.md` | Running an agent assignment non-interactively and reading its event stream |
| `inventory.example.yaml` | The inventory of that design: capabilities, lanes, roles, accounts. Read by no command |

What is still used from it: the vocabulary, and `dispatch-model.md` as the pattern for the
optional supervisor (`../implementation-plan.md`, stage 8).
