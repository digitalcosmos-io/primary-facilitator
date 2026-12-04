# OKF — this repository as a knowledge graph

A machine-readable graph of **this repository**: its commands, scripts, tests, directories,
documents, the concerns that cross them and the rules that must hold. It is linked data —
**JSON-LD** with the **schema.org** vocabulary and two small namespaces — so a tool or an agent
can load it, follow edges and ask questions: "which command runs which script", "which rules
are held by a test and which are only stated", "what is still planned", "what follows this
step, and what ends this loop".

The prose half is `README.md`, `CLAUDE.md` and `docs/`. This is the same repository as a graph.
A node is a **citation**, never a source of truth: for a value, read what its `source` names.

## Namespaces

| Prefix | IRI | Purpose |
|---|---|---|
| `schema` | `https://schema.org/` | Standard vocabulary |
| `primary-facilitator` | `https://primaryfacilitator.com/kg/` | This repository's nodes |
| `run` | `https://primaryfacilitator.com/kg/runners/` | The sub-graph in `runners/okf/` |
| `cfg` | `https://primaryfacilitator.com/kg/config/` | The sub-graph in `config/okf/` |
| `okf` | `https://primaryfacilitator.com/kg/okf/` | The format's meta-types: `okf:Entity`, `okf:Subsystem`, `okf:Invariant`, `okf:Workflow` |

The identifiers live under the project's own domain, so each can be given a page there. The
prefix is the project's full name, as everywhere else (`docs/integration.md` → "Names").

## Structure

```text
okf/
├── README.md              this file
├── context.jsonld         the shared @context; every other file points at it
├── application.jsonld     the root node: primary-facilitator:PrimaryFacilitator
├── subsystems.jsonld      okf:Subsystem — the stages of the build order and the planned
│                          interface, each with its status (done | written | planned)
├── invariants.jsonld      okf:Invariant — the load-bearing rules: the rule, the rationale, the
│                          mechanism that holds it and the nodes that enforce it
├── workflows.jsonld       okf:Workflow — procedures as graphs of steps: what follows what,
│                          where a step fans out, where it loops and what stops the loop
└── entities/
    ├── commands.jsonld    one node per make target: group, description, the script it runs
    ├── scripts.jsonld     one node per script and per test, and what each test tests
    ├── directories.jsonld one node per top-level directory
    └── documents.jsonld   one node per document and finding

runners/okf/               what runs on the cluster: the image, the stage runner, the manifests
config/okf/                the configuration formats: cluster.conf, the project profile, the
                           planned project manifest
```

A directory gets its own `okf/` when someone can sensibly work inside it without the rest:
`runners/` (what a job is made of) and `config/` (what an operator or a project writes). Each
sub-graph defines nodes only under its own prefix and points up into the root with edges.

## Conventions

- **`@id`** is `primary-facilitator:<Name>`: `primary-facilitator:CmdTestRun` for a command, `primary-facilitator:ScriptTest` for a script,
  `primary-facilitator:TestTestRun` for a test, `primary-facilitator:Dir…`, `primary-facilitator:Doc…`, `primary-facilitator:Finding…`. Stable; edges point at it.
- **Edges** are `relatesTo` objects carrying `predicate` and `target` (`runs`, `tests`,
  `sources`, `governedBy`, `describedBy`, …). A bare string is malformed.
- **`status`** — `done`: run for real · `written`: code exists, exercised with `DRY_RUN=1` or
  against disposable hosts only · `planned`: no code. It is the same vocabulary as
  `docs/implementation-plan.md`.
- **`mechanism`** on an invariant — `gate` (the graph gate), `test` (a test under `tests/`),
  `code` (the scripts refuse it), `none` (stated in guidance, held by nothing mechanical),
  joined with ` + `. **The `none` ones are the ones to read twice.**
- **Formatting** — one space of indentation, so an addition is a small diff.

## Workflows

A procedure that has more than one step, a fork or a loop is an `okf:Workflow`: the steps of
`make dev-verify`, a change to this repository, one verification of a project's commit, the
stages of one commit, one commit through a pipeline. `make dev-workflow` lists them and
`make dev-workflow NAME=ChangeHere` prints one step by step.

| Key | On | Says |
|---|---|---|
| `shape` | the workflow | `dag`: no step is reached twice. `cyclic`: a step may be reached again |
| `enters` | the workflow | the step it starts at |
| `step`, `label` | a step | its name, unique in the workflow, and what happens |
| `then` | a step | the steps that may follow. Several is a fork or a choice; none ends the workflow |
| `does` | a step | the node that carries it out: a command, a script |
| `each` | a step | what it is repeated over, side by side: the stages of a round, the shards of a stage |
| `stop` | a step of a loop | what ends the loop, and what happens then |

The three shapes an agentic workflow takes are all here. A **pipeline** is a `dag`. **Fan-out
and fan-in** is a step with `each`, or several steps in `then`, followed by one step they all
lead to. A **loop that corrects itself** (verify, fix, verify again; run, retry at the next
size) is `cyclic`, and the gate refuses it until a step of the loop carries a `stop`.

A workflow describes; it starts nothing. The facilitator provides resources and does not
orchestrate a project (`docs/integration.md`): these are its own procedures, written so a person
or an agent can walk them and know where each one ends.

## How to consume

1. Merge every `*.jsonld` under `okf/`, `runners/okf/` and `config/okf/` into one `@graph`.
2. Resolve `@id` references to traverse command → script → test, subsystem → invariant.
3. Query, for example: every `okf:Invariant` whose `mechanism` contains `none`; every command
   with `status` `written`; every node whose `subsystem` is `primary-facilitator:ConsumerInterface`.

**From another project's graph.** A project that uses the facilitator declares the `primary-facilitator:` prefix
in its own context and points an edge at a node here — typically from its "verification
executor" node to `primary-facilitator:ConsumerInterface`. Its own format prefix differs from `https://primaryfacilitator.com/kg/okf/`; the
types carry the same three names, so one extra line in its context maps them and the graphs
merge with every node keeping its identity.

## The gate

`make dev-okf` (`scripts/check-okf.py`, also run by `make dev-test`) holds:

1. **Integrity** — every file parses, every `@id` is defined once, every reference resolves,
   every edge is `{predicate, target}`.
2. **Paths** — every `path` and `source` a node names exists.
3. **Coverage, both ways** — every make target, every script under `scripts/`, every test under
   `tests/` and every top-level directory has a node; every command node is a real target; every
   target sits in its group's file under the group's name.
4. **Sub-graphs** — each defines ids only under its own prefix, and its edges into `primary-facilitator:` resolve.
5. **Workflows** — each starts at one of its steps, reaches every step from there and follows
   only its own steps; a `dag` reaches no step twice; in a `cyclic` one every loop passes a step
   with a `stop`.

What it does not check: that a description is still true. Re-read a node when you change the
thing it cites. `tests/okf.sh` proves the gate fails the cases above.

## Adding to it

Add the node **in the change that adds the thing**: a target in `entities/commands.jsonld`, a
script or test in `entities/scripts.jsonld`, a document in `entities/documents.jsonld`, a rule in
`invariants.jsonld`, a procedure with a fork or a loop in `workflows.jsonld`. The gate names what is missing.
