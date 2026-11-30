# Consumer kit

What a project copies into its own tree to use a primary-facilitator when one is installed, and
to keep working unchanged when none is. Nothing here is imported at run time: copy the files,
read them, own them. Design: `../docs/integration.md`.

| File | Copy it to | Does |
|---|---|---|
| `primary-facilitator.sh` | e.g. `tools/primary-facilitator/primary-facilitator.sh` | `run <stage> -- <local command>`: the cluster when usable, else the local command; one line says which. Infrastructure failures fall back, test failures never do |
| `primary-facilitator.mk` | next to it | `$(call on-primary-facilitator,<stage>,<local command>)` for a Makefile, and a `primary-facilitator-status` target |
| `agent-instructions.md` | into the project's agent guidance | Tells an agent the verdict is the same wherever a stage ran, and what not to do about cluster failures |
| `okf-node.jsonld` | into the project's knowledge graph, if it has one | One node with edges into this repository's graph (`primary-facilitator:`) |
| *(generated)* | `.primary-facilitator/project.conf` | The manifest: run `primary-facilitator project init` in the project, then describe its stages |

The full procedure, with what to expect at each step: `../docs/runbooks/03-integrate-a-project.md`.

## Integrating a project, in order

1. `primary-facilitator project init`, then edit `.primary-facilitator/project.conf`: one stage per command that verifies
   a commit in a fresh clone, with what it needs (`docs/project-contract.md`).
2. Copy `primary-facilitator.sh` and wrap **one** verify entry point with it. Leave the rest alone.
3. `PRIMARY_FACILITATOR_MODE=local` must behave exactly as before the change. Check that first.
4. `primary-facilitator.sh status`, then run the wrapped command: it says where the stage ran.
5. Add the agent instructions. Wrap further entry points once the first has run for a while.

## What the helper guarantees

- No `primary-facilitator` on `PATH`, a facilitator that is not usable, or one speaking another contract: the
  local command runs, with one line saying why.
- A stage that fails on the cluster fails the command with the stage's own exit code. It is
  **not** re-run locally: a red test is a red test.
- A cluster failure (exit 90–93) is not the stage's: under `auto` the local command runs
  instead; under `PRIMARY_FACILITATOR_MODE=cluster` the code is returned and nothing runs locally.

`tests/consumer.sh` in this repository holds each of these.
