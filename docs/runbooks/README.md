# Runbooks

Step-by-step procedures for an operator. Each one says what to run, what you should see, and
what to do when you do not. They describe the commands as they are; the reasons are in the
documents each runbook links to.

| # | Runbook | Use it when |
|---|---|---|
| 1 | [Set up a cluster](01-set-up-a-cluster.md) | You have a primary and lab machines and nothing installed |
| 2 | [Add, remove or replace a machine](02-machines.md) | The lab changes size |
| 3 | [Integrate a project](03-integrate-a-project.md) | A project should run its verification on the cluster; stage E: what still keeps its work off it (`primary-facilitator project audit`); stage F: keeping it current (a kit behind, sizes from measured use, runs that wait, images built in every run) |
| 4 | [Run and read a verification](04-run-a-verification.md) | Day to day: start a run, read its verdict, find its log |
| 5 | [Power and maintenance](05-power-and-maintenance.md) | Switching the lab off or on, changing a setting, freeing disk |
| 6 | [When something is wrong](06-troubleshooting.md) | A symptom you can name: "not usable", a run that waits, exit 90 |
| 7 | [Divide a test stack among the machines](07-pipelines.md) | A project's test stack needs more than one machine has; who holds a pipeline, following, cancelling and giving back a run |
| 8 | [Operator machines, sessions, moving the primary](08-operator-machines.md) | Another machine should use the cluster (and how many runs it may have at once), work should survive your terminal, or the primary moves to a dedicated machine |

Conventions used in all of them:

- Commands are run on the **primary**, from this repository, unless a line says otherwise.
- **`DRY_RUN=1`** after any command prints what it would do and changes nothing. Use it the
  first time.
- **`NODE=<name>`** limits a `node-*` or `cluster-*` command to one machine.
- A command that asks you to type `yes` takes **`CONFIRM=yes`** instead, for a shell without a
  terminal (a script, an agent session). Use it only for what you have looked at with `DRY_RUN=1`.
- A step marked **(sudo)** asks for your password on the primary and cannot be run by an agent.
- State markers: **proven** = run for real on a lab · **written** = tested, not yet run for real.
