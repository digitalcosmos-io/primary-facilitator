<!-- Copy into your project's agent guidance (for example its CLAUDE.md or AGENTS.md). -->

## Verification may run on a cluster

This project can run its verification stages on a primary-facilitator cluster when one is
installed on this machine. **You do not choose where a stage runs.** Run the project's ordinary
verify command; it decides, and it prints one line starting with `[primary-facilitator]` saying
where the stage ran and why.

- **The cluster tests the commit; a local run tests the working tree.** They are the same only
  when nothing is uncommitted. With uncommitted changes the verify command runs locally and says
  so: that is correct, not a fault. Commit first if you want the cluster to do the work.
- **`[primary-facilitator] … running locally (…)` is normal**, not a problem to fix: none is
  installed, its cluster is off, this project is not set up for it, or the tree is not committed.
- **`[primary-facilitator] … not run — …` with exit 94 means the stage is kept off this
  machine on purpose** (the project marked it to run on the cluster or not at all). Do not run
  its local command by hand to get around it; say that the stage could not run and why.
- **Exit codes 90 to 99 are never about the code.** Do not change code because of them. Under the
  default setting a cluster failure is followed by a local run by itself.
- **If your command is cut off, the run continues on the cluster.** Its id is on the first
  `[primary-facilitator]` line. Read it with `primary-facilitator logs <id>`; do not start it again.

Commands you may call, which only read:

| Command | Tells you |
|---|---|
| `primary-facilitator discover` | whether a cluster is usable here, and why not; whether this project's copy of the kit is the one the installation ships |
| `primary-facilitator capacity` | what is free; "would queue" means starting more runs of that stage gains nothing |
| `primary-facilitator status` | the runs of this project; for one that ended, what it used beside what it reserved |
| `primary-facilitator queue` | each run of this project that waits: its place, what it waits behind, the node and time it is expected at, the nodes it can never go to and why |
| `primary-facilitator logs <id>` | the full log of a run, also after it has finished |
| `primary-facilitator benchmark` | what this project's runs reserved against what they used, per stage and node: the figures to size a stage from |
| `primary-facilitator project audit` | what still keeps this project's work off the cluster: the manifest and its level, the kit's copies, verification targets that start containers without the helper |
| `primary-facilitator project suggest` | for each such target, the stage to add and the recipe split in two; it writes nothing |

`primary-facilitator policy` also only reads: it says which level holds on this machine and where
it comes from.

One command stops things, and only what you started: `primary-facilitator stop <id>`.

- Use it for a run **your own session** started that is no longer wanted (its commit is replaced)
  or that waits for a node its size rarely gets: `queue` says so. Then `primary-facilitator stop <id>
  --requeue --size small --reason '…'` submits it again smaller; a verify command that is following
  the run follows the new one, so do not start it again.
- `primary-facilitator stop --mine --state pending --dry-run` lists what you left waiting; without
  `--dry-run` it stops them.
- **Never use it to get past a red**, or to make room by stopping a run whose verdict is needed.
- `refused` is an answer: the run is another session's, or nobody's on record. Do not look for a
  way round it, and do not set another session's name; tell the operator.
- A stopped run ends with exit 97. It is not a verdict on the code.

Commands you must not call: `primary-facilitator run`, `primary-facilitator wait` and
`primary-facilitator cancel` (the verify command starts and follows runs, under this project's
rules), `primary-facilitator policy set` (where stages run on a machine is its operator's
decision), and `kubectl` or `docker` to work around a failed run. Do not edit
`.primary-facilitator/project.conf` to make a stage pass: that file describes how this project
is verified, and changing it is reviewed like any other change to that.
