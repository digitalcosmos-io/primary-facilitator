# Contributing

- **Every change on its own branch, landed through a pull request**; nothing is committed to
  `main` directly. The steps, and where the loop ends: `make dev-workflow NAME=ChangeHere`.
- **Verify, fix, verify again has an end.** Green ends it. The same check red three times
  running: stop and say what it reports. A check is never weakened to pass it.
- **Before any commit**: `make dev-verify` — lint, the knowledge graph and every test, on your
  own machine. **Nothing runs on the code host**: there is no hosted pipeline, on purpose, and
  the graph gate refuses one (the tests need Docker; they use throwaway containers and a temporary directory, never your
  `config/local/`).
- **A new make target** is named `<group>-<action>`, lives in `make/<group>.mk`, supports
  `DRY_RUN=1` if it changes anything, and gets a node in `okf/entities/commands.jsonld` whose
  description is the text after `##`. `make dev-okf` says what is missing.
- **No real names**: no project, host, address, account or token in a file, a commit message or
  a branch name. Use `example-org/example-project`, `lab-host-a`, `192.0.2.x`.
- **A finding from a real run** goes in `docs/findings/`, saying what was measured and what is
  still open, with nothing that identifies the lab or the project.
- The rules an AI agent follows here are in `CLAUDE.md`; they apply to people too.
