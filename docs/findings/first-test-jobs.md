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

## A network policy admits a new pod a moment after it starts

The source service is limited to its project's namespace by a network policy. Measured: a pod
of that namespace was refused in its first second and admitted from about three seconds on;
a pod of another namespace stayed blocked. A job fetches its commit the moment it starts, so
every run failed with "connection refused" — reported, correctly, as infrastructure (exit 90).
The stage runner now retries the fetch for a quarter of a minute. Any workload behind a network
policy that is contacted by freshly started pods needs the same patience.

## Fixed along the way

- The stage command must travel on the pod, not only on the job, for the runner to read it.
- An invalid `SIZE=` or `STAGE=` was reported but the run was submitted anyway, with empty
  values; both now stop the command. Caught by the offline test before it reached the cluster.
- A git image without the `daemon` subcommand: the source service now uses the project's own
  runner image.

## Through the consumer interface

The same stages, started with `primary-facilitator run` from the project's own directory instead of `make` here:

- **A passing stage**: verdict `passed`, 11 seconds including the retried fetch.
- **A failing stage**: verdict `failed` with the stage's own exit code.
- **A cluster failure** (the source refused the connection): verdict `infrastructure`, exit 90.
  Nothing about it looked like a failing test.
- **The source pod holds the repository and nothing else**: listing it shows the contents of
  `.git`; a directory of the working tree is not there.
- **`primary-facilitator` did not rebuild the runner image when only the runner changed**, because it compared
  the profile alone. The fix above therefore did not reach the jobs at first. The image is now
  checked before every run.

## The gate set with full history

The project's whole gate set again, with `fetch_depth = 0`: 11 minutes on one machine at the
large size, 112 of 122 checks passing. Full history fixed one of the eleven that had failed on
a single commit. Eight of the remaining ten need what a job still lacks — other refs (the
trunk), a git identity, a signed-in code-host command; two are not yet explained. The lesson
is for the project as much as for the facilitator: a stage meant for the cluster holds the
checks a fresh clone can judge, and the rest stay in a local stage (`docs/runbooks/03-integrate-a-project.md`).

## With the lab switched off

The four lab machines were powered off (`node-poweroff`, its first real use), so a way to run a
job on the primary itself was added (`--on-primary`) and used to prove what had only been
tested as text:

- **A stage on the primary**: passed in 18 seconds; the job tolerates the primary's taint and
  pulls its image from the registry under `localhost`.
- **Out of memory, then the next size**: a stage holding 300 MB was killed at 128Mi and
  submitted again by itself at 768Mi, where it passed; the killed run was gone from the cluster
  at once. With the size named, it ended as 93 and said there was nothing larger to try.
- **Detach and wait**: a detached run was followed to its verdict by `wait`, which exited with
  the stage's code (0 for a pass, 3 for a stage that exits 3); its log could be read afterwards.
- **The trunk in a job**: with `fetch_refs = main` the job had `origin/main` and was still on
  its own commit.
- **A wrong refusal, found this way**: `wait`, `logs`, `status` and `cancel` refused with "not
  usable" while no test node was ready. They only read runs that exist; they now need the
  cluster to answer, not the lab to be on.
- **A test stage that was too small is a fair warning**: a stage given 64Mi was killed while
  fetching a large repository, before its own command started. A stage's memory has to cover
  the clone as well.

## An image from the cluster registry, inside a job

A small image was put in the cluster registry with `image-mirror`, and a stage with its own
Docker daemon pulled and ran it from the registry's address, 26 seconds end to end. Two things
came out of it:

- **The first attempt died before the stage started.** With a private Docker daemon the runner
  container was given a fifth of the stage's size; of 1Gi that is about 200Mi, and fetching a
  large repository needs more. The runner now keeps at least 512Mi (or half of a size too small
  for that), and the daemon the rest.
- **The job's Docker daemon is told the registry's real address**, not the cluster-wide name:
  that name is only known to the nodes' own container runtime.

## Open

- The stage that matters, the project's "verify what changed" with its local stack inside the
  job: needs the project's test composition and a decision on its credential inputs.
- A shallow fetch has no history; a stage that compares against the trunk needs more than one
  commit. Fetch depth should become a profile setting.
- Inner image pulls go to the public registry on every job; a pull-through cache on the cluster
  would remove both the time and the rate limit. (Since built as an option, `image_cache_port`;
  not yet measured on a real job.)
- (Since built: a run lost with its node is started once more, through the job's
  `podFailurePolicy`; seen on a real, drained reboot: `run-lost-with-its-node.md`.) No `exclusive` stages yet, and `test-run` waits for
  stages one after another rather than running independent ones side by side.
