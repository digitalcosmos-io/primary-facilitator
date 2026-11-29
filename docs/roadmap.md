# Roadmap

The path is an evolution of a workflow that already works by hand, not a replacement of it.
Each phase must leave the fleet working.

## Phase 0 — context (this scaffold)

Vocabulary, the project contract, the manual baseline, example profile and inventory.

## Phase 1 — central control over existing machines (proof of concept)

The nodes stay exactly as they are: hand-built machines, each a complete development host with
its own Docker daemon and provider sign-ins. What changes is that the operator no longer SSHes
into each one. A **control node** does, on the operator's behalf: it starts and watches agent
sessions in `tmux` on every node and decides which node takes which backlog work.

Step 1 — reach and see (read-only)
- [ ] Inventory of nodes (`config/inventory.example.yaml`)
- [ ] Key-based SSH from the control node to every node; `fleet check` proves it
- [ ] `fleet doctor` — run the project's health check on every node, one table
- [ ] `fleet status` — per node: session alive?, what it is working on, last output, load, disk

Step 2 — operate sessions
- [ ] `fleet start|stop|restart <node>` — a named tmux session running the agent in the project checkout
- [ ] `fleet send <node> "<prompt>"` — type into a session; `fleet attach <node>`; `fleet logs <node>`
- [ ] `fleet drain <node>` / `fleet drain --all` — finish the unit in hand, take nothing new
- [ ] Session survives the control node disconnecting; restarted when it dies or its loop expires

Step 3 — delegate work
- [ ] Capabilities per node (declared in the inventory, checked by the project's doctor)
- [ ] Lanes: which kinds of work a node may take, derived from capabilities
- [ ] Roles: exactly one node (or session) holds a serial role such as "merger"
- [ ] Dispatcher (`docs/dispatch-model.md`): one survey per round for the whole fleet; a
      deterministic pick by what is free, which node can verify it and which has a free slot;
      one assignment per node naming its items, never merging; collect a structured result
- [ ] Land: hand ready items to the one node holding the `merger` role
- [ ] Cap on open pull requests: above it, assign fix and land work, not new claims
- [ ] Degraded mode: a node works its lane on its own when the control node is away
- [ ] Stale-claim report: claims whose node has no live session
- [ ] Shared API quota awareness: no polling tighter than the profile allows

Exit criterion: the operator runs one command on the control node and the fleet works the
backlog for a day without anyone opening an SSH session.

## Track T — test cluster (in planning, runs alongside phase 1)

Verification is the bottleneck, and it is what overloads a machine. This track moves test runs
off the machine that does the work: the **primary facilitator** runs the agent sessions, the
lab machines form a k3s cluster that runs each test run as a job, as many at once as their
processors and memory allow. It pulls the k3s install helper forward from phase 3 and does not
need the containerised agent runner of phase 2. Background:
`docs/findings/pipeline-runner-models.md`; cluster design: `docs/cluster-bootstrap.md`; build
order for the whole track, including the supervisor: `docs/implementation-plan.md`.

Step 0 — the primary
- [x] `make primary-init | primary-check`: local configuration, fleet key, readiness table

Step 1 — enrol machines
- [x] `make node-add | node-enroll | node-check | node-forget`: addresses in, fleet key out, one table

Step 2 — form the cluster
- [x] `make cluster-init | cluster-join | cluster-status`
- [ ] `make cluster-leave | cluster-destroy` (written, dry-run only)
- [x] `make cluster-services | cluster-registry`: priority classes, an image registry every node pulls from
- [x] Finding: k3s beside an existing Docker daemon on a lab host (`docs/findings/k3s-beside-docker.md`)

Step 3 — run tests as jobs
- [x] `make project-add | project-check | project-sync`: profile, contract table, namespace and quota
- [x] `make image-build | image-push | image-list`: the runner image and the stage runner inside it
- [x] Stage sizes and `make project-capacity`: which size a run gets from what is free (`docs/findings/stack-sizing.md`)
- [x] Profile fields: stages, command per stage, sizes, required node labels
- [x] `make test-run`: submit a run for a commit, wait, read verdict and log — one command an agent can call
- [x] `make test-status | test-logs | test-cancel | test-queue`
- [x] Private Docker daemon per job; commits served from the primary (`docs/findings/first-test-jobs.md`)
- [ ] Finding: memory and time of one full verification run, with the project's stack, in a pod

Whether this track replaces "an agent session on every node" or runs beside it is open
(`docs/cluster-bootstrap.md` → "Open decisions").

## Integration track — a package projects discover and use

The facilitator as an independent package: a command a project's workflow discovers, a
versioned machine-readable interface, the project's own manifest, a consumer kit. Design:
`docs/integration.md`; stages I1–I8: `docs/implementation-plan.md` → "Integration track".
The repository's knowledge graph is in `okf/`.

## Phase 2 — containerised runner (Docker-in-Docker)

Replace the hand-built node with a reproducible runner image, one or more per node, each with a
private inner Docker daemon. The control node, inventory, lanes and dispatcher carry over; only
the transport target changes from "tmux on the host" to "supervisor in a container".

- [ ] Base image + project toolchain layer
- [ ] Non-interactive credential delivery per provider, with preflight
- [ ] Supervisor entrypoint: bootstrap → preflight → heartbeat loop
- [ ] Private inner Docker daemon per runner; persistent workspace and agent-home volumes
- [ ] Resource limits and pruning
- [ ] Mixed fleet: phase 1 nodes and container runners side by side during migration

## Phase 3 — k3s / k8s

- [ ] Runner as a StatefulSet (stable identity, per-pod volumes)
- [ ] Secrets via Kubernetes Secrets or an external store
- [ ] Inner services as a sidecar daemon
- [ ] Dispatcher as an in-cluster controller; lanes as node labels / affinity
- [ ] Manifests (Helm or Kustomize) and a k3s install helper for lab hosts

## Open decisions

Phase 1
2. **How a result gets back from a node**, and whether assignments run headless or are typed
   into an interactive session. See `docs/dispatch-model.md` → "Open questions".
3. **Where lane and role assignments live** so every node reads the same truth: pushed to each
   node as a file by the control node, or published on the code host. A file is simpler; the
   code host survives a node that was offline during the push.
4. **Reading session state.** Scrape the tmux pane, read the agent's own session records on the
   node, or rely on the project's claims on the code host. Likely all three, in that order of trust reversed.
5. **Interactive session vs. headless invocation** inside tmux. Interactive matches today and
   lets the operator attach and steer; headless gives a machine-readable event stream. A first
   experiment (`docs/findings/headless-assignment.md`) shows headless works on a hand-built
   node. Leaning: headless inside tmux for assignments, interactive kept for the operator.
6. **Non-Linux nodes** (a macOS node is needed for some build targets): supported in phase 1
   over SSH + tmux; out of scope for the container runner.

Phase 2+
7. **Inner Docker**: privileged DinD (leaning, on dedicated lab hosts) vs. rootless/sysbox vs. host socket.
8. **Agent credentials**: long-lived token in the environment vs. mounted credential file.
9. **Runners per host**, bounded by the memory of a full verification run.
