# Finding: first real cluster, k3s beside an existing Docker daemon

**Status: measured once, on an idle lab.** One primary and four lab machines, all Ubuntu LTS on
the same kernel, every lab machine already running a Docker daemon with stopped containers and
user-defined networks. Sections under "Open" were not exercised.

## What was run

`primary-init`, `primary-check`, `node-add` × 4, `node-enroll`, `node-check`, `cluster-init`,
`cluster-join` for one node, checks, then `cluster-join` for the rest, `cluster-status`.

## Measured

- **Install and join worked first time** with the settings in `docs/cluster-bootstrap.md`: stable
  channel, agents pinned to the server's version, bundled ingress and load balancer disabled.
  Each node was `Ready` within about a minute of the installer starting.
- **The reserve is honoured.** A machine with 2 CPUs and 7.3 GB, reserve 500m / 1Gi, offers
  1500m and about 6.1 GB; the others match the same arithmetic.
- **The primary takes no test pods.** A pod selected by `primary-facilitator/role=test` only ever
  landed on lab machines. (Since 0.2.4 it may, after the test nodes, with `primary_schedulable =
  1`; runbook 2.)
- **Pod networking works across every pair of nodes**: one pod per lab machine, each fetched a
  page from every other pod by pod address, and resolved cluster DNS (which runs on the primary).
- **Docker keeps working on a joined node**: a new container started and reached the internet
  while the k3s agent ran; both services stayed active. Docker's `FORWARD DROP` policy did not
  get in the way of pod traffic.
- **Idle cost of the agent is about 130 MB** of memory on a node (roughly 550 MB used before,
  680 MB after), and no measurable CPU.
- **Swap enabled on the nodes did not stop k3s** from starting.
- **No host firewall was active** on any machine, so no ports had to be opened.

- **An image built on the primary runs on every lab node.** Pushed to the registry on the
  primary under `localhost`, pulled by all four nodes under the cluster-wide registry name.
  Writing the registry mapping restarts a node's agent; nodes stayed `Ready` throughout.

- **A nearly full disk on the primary took the registry down.** The kubelet's default is to
  evict pods when less than 5% of the disk is free. On a workstation with a large disk that is
  tens of GB still free: the node reported disk pressure, the registry pod was evicted and its
  replacement could not be scheduled, so nothing could be pushed. `cluster-init` now sets an
  absolute floor instead (`primary_min_free_disk`, default 5Gi), `primary-check` fails when
  the disk is near the floor in force, `cluster-status` prints any pressure a node reports, and
  `primary-facilitator discover` answers "not usable" while the registry is down. Applying the floor to an
  existing cluster means running `make cluster-init` again.
- **Freeing space did not bring it back, and that is by design.** k3s sets the kubelet to start
  evicting below 5% free and to keep reclaiming until 10% more is free, so pressure that began
  at 5% is only lifted at 15%. With 12% free the node still reported disk pressure twenty
  minutes later and the registry stayed unschedulable. The floor that `cluster-init` writes
  therefore sets both values: where pressure starts, and a 1Gi margin to clear it.

## Consequences

- Stage 3 of `docs/implementation-plan.md` (`cluster-init`, `cluster-join`, `cluster-status`)
  is done as far as forming a cluster goes.
- `node-prepare` (stage 2) had nothing to do on this lab. Its firewall part stays unproven.
- Memory, not CPU, bounds concurrency here: most machines offer about 6 GB to tests.

## Open

- `cluster-leave` and `cluster-destroy` have not been run for real; whether a node is left
  exactly as found is unproven.
- A Compose stack with published ports running beside test pods on the same node.
- Behaviour of a test pod at its memory limit on a node with swap.
- A machine with an active host firewall.
- The primary rebooting or sleeping while runs are in flight.
