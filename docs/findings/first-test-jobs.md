# Finding: the first test jobs on the cluster

**Status: measured once on the first lab, with one real project.** Cheap stages only: stages
that need the project's full local stack or its credentials were not run (see "Open").

## What was run

`make test-run` for single stages of the project's current commit, with the commit served from
the primary (`pipeline_source = primary`): a toolchain check, a stage that starts a container
on the job's private Docker daemon, a stage that fails on purpose, and the project's whole
workspace gate set, three runs of it submitted at once.

## Measured

- **Submit to verdict in 8 seconds for a trivial stage**, including scheduling, a shallow fetch
  of one commit of a large repository from the primary, and the stage itself. The image was
  already on the node.
- **An unpushed commit is fetchable by id** from a read-only git service in the cluster that
  mounts the primary's checkout. It is a cluster-internal service: not reachable from the LAN,
  no token involved.
- **The private Docker daemon works as a sidecar**: the stage pulled and ran a container and
  called Compose; the daemon was reached over a socket in a shared volume (no TCP port), and it
  shut down by itself when the stage ended, so the job completed. About 30 seconds end to end,
  most of it the daemon starting and the inner image pull.
- **A failing stage fails the run with the stage's own exit code**, and `make` exits non-zero.
- **Three runs executed at once on three different nodes.** Sizes were chosen from free
  capacity at submission: the first two got the large size, the third the small one because
  only a smaller node was left. A fourth run, submitted with a higher priority, waited for a
  node and then ran.
- **The project's gate set used almost no memory** (around 100–160 MB) and up to 5 CPUs: for
  that stage, CPU is the size that matters.

## A job could not signal its own children

The project's whole gate set, run as a stage, never finished: three runs sat for the full
60-minute deadline and were killed. They were not slow. Inside the job, `timeout 2 sleep 30`
never returned and `kill` on a process's own child answered "Permission denied".

Cause, from the node's kernel log: the container runtime's default AppArmor profile denied the
`signal` operation. On nodes with AppArmor 5 a container's processes carry a stacked label
(`<profile>//&unconfined`), which the profile's own "signal my peers" rule does not match. So
every `timeout`, every `kill`, every test harness that stops a helper process silently fails,
and any suite that waits for a helper to die waits forever.

Fix, in the job only: the stage container sets `appArmorProfile: Unconfined` (and
`allowPrivilegeEscalation: false`; it still runs as an unprivileged user). Nothing on the node
is changed. A stage that runs `timeout 2 sleep 30` now reports exit 124 after 2 seconds, and the
gate set gets past the suites it used to hang in.

Worth keeping in mind for any workload on such nodes: a pod that needs to signal its children
needs the same setting. How to notice it: a job that is alive, uses no CPU and has a `timeout`
process older than its own limit.

## Fixed along the way

- The stage command must travel on the pod, not only on the job, for the runner to read it.
- An invalid `SIZE=` or `STAGE=` was reported but the run was submitted anyway, with empty
  values; both now stop the command. Caught by the offline test before it reached the cluster.
- A git image without the `daemon` subcommand: the source service now uses the project's own
  runner image.

## Open

- The stage that matters, the project's "verify what changed" with its local stack inside the
  job: needs the project's test composition and a decision on its credential inputs.
- A shallow fetch has no history; a stage that compares against the trunk needs more than one
  commit. Fetch depth should become a profile setting.
- Inner image pulls go to the public registry on every job; a pull-through cache on the cluster
  would remove both the time and the rate limit.
- No retry of a run lost with its node, no `exclusive` stages yet, and `test-run` waits for
  stages one after another rather than running independent ones side by side.
