# Consumer kit

What a project copies into its own tree to use a primary-facilitator when one is installed, and
to keep working unchanged when none is. Nothing here is imported at run time: copy the files,
read them, own them. Design: `../docs/integration.md`.

| File | Copy it to | Does |
|---|---|---|
| `primary-facilitator.sh` | e.g. `tools/primary-facilitator/` | `run <stage> -- <local command>`: the cluster when usable and the tree is committed, else the local command; one line says which. `status`; `version` |
| `test-primary-facilitator.sh` | next to it | The helper's own assertion suite. It needs only bash, git and the helper, and stands in for the cluster with a stub it writes itself. Run it after copying and after every update |
| `primary-facilitator.mk` | next to it | `$(call on-primary-facilitator,<stage>,<local command>)` for a Makefile, and a `primary-facilitator-status` target. Every name it defines carries the project's name |
| `agent-instructions.md` | into the project's agent guidance | What an agent may read (`discover`, `capacity`, `status`, `logs`), what it must not call (`run`, `wait`, `cancel`), and that 90 to 99 is never about the code. The same split is what a command-blocking hook should allow and deny |
| `okf-node.jsonld` | into the project's knowledge graph, if it has one | One node with edges into this repository's graph |
| *(generated)* | `.primary-facilitator/project.conf` | The manifest: run `primary-facilitator project init` in the project, then describe its stages |

The full procedure, with what to expect at each step: `../docs/runbooks/03-integrate-a-project.md`.

## Integrating a project, in order

1. `primary-facilitator project init`, then edit `.primary-facilitator/project.conf`: one stage per command that verifies
   a commit in a fresh clone, with what it needs (`docs/project-contract.md`).
2. Copy `primary-facilitator.sh` and its suite `test-primary-facilitator.sh`, run the suite, and
   wrap **one** verify entry point, outside your own test lock. Leave the rest alone.
3. `PRIMARY_FACILITATOR_MODE=local` must behave exactly as before the change. Check that first.
4. `primary-facilitator.sh status`, then run the wrapped command: it says where the stage ran.
5. Add the agent instructions. Wrap further entry points once the first has run for a while.

## What the helper guarantees

Each line is a case in `test-primary-facilitator.sh`.

- **Not usable means local.** No `primary-facilitator` on `PATH`, an installation that is not
  usable, or one speaking another contract: the local command runs, with one line saying why.
- **The cluster tests a commit, the local command tests the tree.** With anything uncommitted,
  `auto` runs locally and says so, and `cluster` refuses (exit 94). The same in a linked worktree.
- **A red test is a red test.** A stage that fails on the cluster fails the command with the
  stage's own exit code, 2 and 3 included. It is not re-run locally.
- **A cluster failure is not the stage's.** Exit 90 to 99 from the cluster: under `auto` the
  local command runs instead; under `cluster` the code is returned and nothing runs locally.
- **Its own codes do not collide with a stage's**: 94 for "not usable" under `cluster`, 95 for a
  wrong call.
- **A stopped helper does not stop the run.** The run id is on the first line it prints; when it
  is interrupted it says the run continues and names `primary-facilitator wait`, `logs` and
  `cancel` for it. It does not cancel: a time limit on the caller should not waste the run.
- **It says what it is**: `version` prints the helper's version and the contract it speaks, for
  a health check to show beside the installed command's.

## Rules for the project that copies it

- **Take your own test lock inside the local command**, not around the helper. Around it, a run
  on the cluster would hold the lock while using none of the machine.
- **Do not let a stage exit with 90 to 99.** They are reserved.
- **Let agents read, not run.** `discover`, `capacity`, `status` and `logs` only read. `run`,
  `wait` and `cancel` belong to the verify command.
- **Not checked on macOS.** The helper and its suite are written for bash 3.2 and use nothing
  beyond POSIX `sed`/`grep`, but they have only been run on Linux. Run the suite there first.
