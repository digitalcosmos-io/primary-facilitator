---
description: Walk one workflow of this repository's knowledge graph, step by step, and stop where it says to
argument-hint: "[workflow name, e.g. ChangeHere | DevVerify; none lists them]"
---

Walk a workflow of this repository: $ARGUMENTS

The procedures of this repository are graphs in `okf/workflows.jsonld`. Do not work from memory
of what the steps are; read them.

1. With no argument, run `make dev-workflow`, show the list and ask which one. Stop there.
2. Run `make dev-workflow NAME=<name>` and read every step: `then` (what may follow), `does`
   (the command or script that carries it out), `each` (what it fans out over) and `stop`.
3. Start at the step marked `>`. Carry out one step at a time; after each, say in one line
   which step ended, with what result, and which step in its `then` follows and why.
4. **Fan-out.** A step with `each` is done once per item. Items that do not depend on each
   other may run side by side (separate agents for independent work, one command for a set of
   jobs); the next step starts only when all of them have ended.
5. **Loops.** When a step leads back to one already done, count the round. Before going round
   again, read the `stop` on the loop's steps. If it applies, stop: report what the step said,
   how many rounds were made, and what a person has to decide. Never go round again past a
   `stop`, and never change a check, a limit or the workflow itself to get past one.
6. A step that says the operator decides (a commit, a merge) is not yours: say that it is
   reached and wait.
7. End with the path taken through the graph, as the step names in order.

If the task at hand has a fork or a loop and no workflow describes it, say so and propose the
steps; adding one is a change like any other (`make dev-workflow NAME=ChangeHere`).
