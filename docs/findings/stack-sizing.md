# Finding: a project's local stack is sized for one machine, and that is the limit on a cluster

**Status: read from one real project's configuration and one observation of it under test;
nothing was changed or timed.** What a project built for a single development machine has to
offer before a cluster can make its verification faster, and what the facilitator does with it.

## What a single-machine stack looks like

- **One stack per host, shared by every worktree.** Fixed project name, fixed container names,
  fixed ports. Tests of any branch run against that one stack, so a host-wide lock allows one
  test run at a time, however many cores are idle.
- **Resource limits are literals in the Compose files**, chosen so the whole stack fits a modest
  machine: a couple of CPUs and a couple of GB for the container the test suite runs in, a
  couple of CPUs for the database.
- **Worker counts are literals elsewhere**, and nothing ties the two together. Observed: a test
  runner configured for 8 parallel workers inside a container limited to 2 CPUs and 2 GB, running
  pinned at both limits on a 12-core machine that was otherwise mostly idle.
- **The stack is a development stack.** Hot-reload servers, admin UIs, documentation servers and
  an optional local model server start with it; idle, they held most of the memory in use. A test
  run needs a fraction of them.
- **The project already knows which tests a change needs**: a map from paths to independent
  segments and a command that prints the segments a branch touches, without running anything.

## Conclusions

1. **More machines do not help until the limits move.** A job given 7 CPUs still runs its suite
   in a 2-CPU container. Sizes must be something the stack accepts from outside.
2. **CPU and memory must be chosen together, by the project.** Raising workers without raising
   memory fails the suite; the project is the only party that knows the ratio.
3. **Where it runs is one input, not three code paths.** "A laptop", "the primary" and "a job on
   the cluster" differ only in how much the stack may use and which services it needs. One
   mechanism — a named size the project maps to its own limits and worker counts — covers all.
4. **On a cluster the fixed names stop mattering.** Each job has a private inner Docker daemon,
   so a stack that cannot be relocated on one host needs no change to run once per job.
5. **A test run needs a test stack**: only the services its segments use, started
   non-interactively in a fresh clone. This is the larger piece of work, and it is the project's.
6. **How hungry a run is depends on what changed.** The segment map gives that before anything
   runs; the facilitator should read it rather than size every run for the worst case.

## What the project provides (now part of `docs/project-contract.md`)

- Stack limits and test worker counts that follow **one input**: a size name, or a CPU and
  memory budget from the environment. Today's values remain the default.
- A **test composition** of the stack — what a given segment needs, nothing else — and a
  non-interactive way to start it in a fresh clone.
- Per segment (or stage), the **sizes it can run at**, and a command that lists the segments a
  commit touches.

## What the facilitator does

- The profile carries sizes per stage (`stage.<name>.size.<label>.cpus / .memory`).
- A run gets **the largest size that fits a node's free capacity when it is submitted**, else the
  smallest, queued. Memory is fixed for the run; CPU may additionally burst above the request
  when the node is idle.
- The job is told what it got: `PRIMARY_FACILITATOR_SIZE`, `PRIMARY_FACILITATOR_CPUS`, `PRIMARY_FACILITATOR_MEMORY_MB`.
- `make project-capacity` shows the choice before anything runs: free capacity per node, each
  size's fit, how many runs the cluster holds at once.
- The same three variables are given to an agent session on the primary, so local runs use what
  the primary has instead of the single-machine default.

## Open

- Real numbers: time and peak memory of one run per size. Nothing here was timed.
- Whether one job per changed segment beats one job per commit once image pulls and stack
  start-up are counted.
- Choosing a size from history (what this segment needed last time) instead of free capacity alone.
