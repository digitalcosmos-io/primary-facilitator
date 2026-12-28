# Cluster bootstrap

How the operator turns lab machines with known static addresses into one test cluster, from the
primary facilitator, with `make` (`make/node.mk`, `make/cluster.mk`, `scripts/node.sh`, `scripts/cluster.sh`).

**Status.** `primary-init`, `primary-check`, `node-add`, `node-enroll`, `node-check` and `node-forget` are implemented and were
run end to end against disposable SSH hosts (`make dev-test`: wrong password, repeat runs,
removal). The
`cluster-init`, `cluster-join` and `cluster-status` formed a real five-machine cluster
(`docs/findings/k3s-beside-docker.md`). `cluster-leave` has since taken a running machine
and a switched-off one out for real; `cluster-destroy` has only been exercised with `DRY_RUN=1`.
Why a cluster at all: `docs/findings/pipeline-runner-models.md`.

## Shape

```
primary facilitator (the operator's machine)          lab machine (× N)
┌───────────────────────────────────────────┐  ssh   ┌──────────────────────────────┐
│ agent sessions: all backlog work happens  │ ─────▶ │ k3s agent                    │
│   here (claim, implement, open PR)        │  key   │  └ test-job pods, one per    │
│ k3s server (control plane, no test pods)  │ ◀───── │    run, sized by requests    │
│ make targets, fleet key, kubeconfig       │  6443  │ whatever else the host runs, │
└───────────────────────────────────────────┘        │   untouched                  │
                                                     └──────────────────────────────┘
```

- The primary **executes the work**; lab machines **verify it**. Tests leave the primary's
  processors; the scheduler packs as many test jobs onto the lab as requests allow.
- **Backend** is the word for what runs the jobs: `docker` (today, per machine), `k3s` (this
  plan), `k8s` (an existing cluster, later). Only `k3s` is built; a `BACKEND=` switch is planned.

## Operator input

Per machine: a name, a static address, a user that can `sudo`. Assumed already true: OS
installed, SSH server running, password login allowed for that user.

Everything real lives under `config/local/` (gitignored). The operator edits **one file**;
the rest is generated:

```
config/local/
  cluster.conf        the one file to edit: settings and one line per machine
                      (template with every setting explained: config/cluster.example.conf)
  ssh/id_ed25519      fleet key, generated here, never leaves the primary
  ssh/id_ed25519.pub
  ssh/config          generated: one Host block per node, IdentityFile + IdentitiesOnly
  ssh/known_hosts     host keys recorded at enrolment
  state/kubeconfig    written by cluster-init, mode 600
  state/primary, state/k3s-version   the server's address and exact version, so agents match it
  state/k3s-install.sh               the installer, fetched once so every node runs the same one
```

A machine is one line, `node <name> <address> <user> [role] [reserve_cpu] [reserve_mem]`, added
by `make node-add` or by hand. A setting is `key = value`; the same name in capitals on the
`make` command line overrides the file for that run.

Every command uses `ssh -F config/local/ssh/config`; the operator's own `~/.ssh` is neither
read nor changed (an empty one is created if the machine has none, because `ssh-copy-id` needs
the directory), so options set there for a host (ciphers, key types) do not apply. The node
names are the `ssh:` aliases the inventory refers to.

## Commands

All support `DRY_RUN=1` (print what would run, and on which machine) and `NODE=<name>` to act on
one machine instead of all.

| Command | Does |
|---|---|
| `make primary-init` | Create `config/local/`, `cluster.conf` and the fleet key; record this machine's address. |
| `make primary-check` | Read-only table: is this machine fit to be the primary. |
| `make node-add NAME=lab-host-a ADDR=192.0.2.11 SSH_USER=agent` | Append the machine to `cluster.conf` (created from the template if absent), regenerate `ssh/config`. Local only. `ROLE=ssh-only` for a machine that must not join; `RESERVE_CPU=`, `RESERVE_MEM=` to change its reserve. |
| `make node-list` | The recorded machines. |
| `make node-enroll` | Create the fleet key if missing. Ask for the password once (no echo). For each node not yet enrolled: record its host key, `ssh-copy-id`, prove key login works with passwords disabled for that connection. Install the sudo rule (below) only with `SUDO_RULE=1`. |
| `make node-check` | Read-only table per node: key login, sudo without password, OS and architecture, CPUs, memory, free disk, cgroup v2, clock offset, ports 6443/8472/10250 free, Docker present, a k3s this tool did not install, address-range clashes. Non-zero exit if a node is not ready. |
| `make cluster-init` | Install the k3s server on the primary, pinned version; write `kubeconfig`. |
| `make cluster-join` | Install the k3s agent on each checked node and join it; label it. |
| `make cluster-services` | Apply the namespace and the priority classes for test runs. |
| `make cluster-registry` | Run the image registry on the primary and point every node at it. |
| `make cluster-status` | Nodes, readiness, allocatable vs. requested CPU and memory, the registry, and a `machines:` report: the record against the cluster, with the fix for each machine that is not simply working. |
| `make node-reserve NODE=…` | Record what a machine keeps back from test jobs; `cluster-join` applies it. |
| `make primary-backup TO=…` | One private archive of `config/local/`. |
| `make cluster-leave NODE=…` | Drain, delete the node, run k3s's own agent uninstaller there. |
| `make cluster-destroy` | `cluster-leave` for all, then uninstall the server and delete the registry's data (`/var/lib/primary-facilitator`: runner and mirrored images). Asks to confirm. |
| `make node-poweroff` | Power off every cluster node, never the primary. Refuses while test runs execute there (`FORCE=1` overrides), asks to confirm, takes each node out of scheduling first. |
| `make node-reboot` | Reboot every cluster node, never the primary; waits until each has really restarted and is Ready, then puts it back into scheduling. |
| `make node-wake` | Switch cluster nodes on with wake-on-LAN (the hardware address is recorded by `node-check`), wait for them and put them back into scheduling. |
| `make node-resume` | After powered-off machines were switched on again: wait for Ready, put them back into scheduling. A machine held back by hand is named, and put back only with `NODE=<name>`. |
| `make node-forget NODE=…` | Remove the fleet key from the node's `authorized_keys`, the sudo rule, and the local entry. |

Runbook order: `primary-init` → `primary-check` → `node-add` (× N) → `node-enroll` → `node-check` → `cluster-init` →
`cluster-join` → `cluster-registry` → `cluster-status`. Each step is safe to repeat.

## How the automated parts work

**Password → key, without extra tools.** `ssh-copy-id` runs `ssh`, and OpenSSH 8.4+ lets a
helper answer the password prompt (`SSH_ASKPASS` with `SSH_ASKPASS_REQUIRE=force`). The script
reads the password once into a variable, exports it only to the helper process, and never
writes it to disk, a log, a command line or `DRY_RUN` output. No `sshpass` or `expect` needed;
older clients get a clear error. Different passwords per node: run with `NODE=` once per node.
A run that finds every node already enrolled asks for nothing.

**One key for the fleet**, not one per node: every key would sit in the same directory on the
same machine, so separate keys add files, not protection. Removal is per node (`node-forget`).

**Host keys** are accepted on first contact at enrolment (the operator vouches for the address
on their own LAN) into the local `known_hosts`, and checked strictly from then on.

**Root on the node.** Installing k3s needs root, and later commands must not prompt. With
`SUDO_RULE=1`, enrolment installs one file, `/etc/sudoers.d/primary-facilitator`, granting that
user **full passwordless sudo**, validated with `visudo -c` before it is moved into place; the
password is fed to `sudo -S` on stdin once. It is off unless asked for: without it nothing is
installed, enrolment says so, and `cluster-join` refuses the node until sudo works without a
password some other way. `node-forget` removes the file.

**k3s install.** Follows what the k3s documentation and the common SSH bootstrappers do, with
the choices that matter here:

- **Settings live in `/etc/rancher/k3s/config.yaml`, not in installer arguments.** The installer
  forgets arguments between runs; a file survives a re-run and an upgrade. The file starts with
  a marker line, and a k3s without that marker is never touched, joined or uninstalled.
- **The installer is fetched once** to the primary and streamed to each node over SSH (the
  installer itself verifies the checksum of the binary it downloads; nodes need internet access
  for that).
- **Agents are pinned to the server's exact version**, recorded at `cluster-init`. The server
  takes `K3S_VERSION=` or, the first time, the stable channel; a repeated `cluster-init` reuses
  the recorded version, so it never moves a working cluster to a newer release by accident.
- **A repeated `cluster-init` or `cluster-join` restarts k3s there.** On a machine that already
  runs the version, the installer changes nothing and does not restart the service, so a new
  setting in the configuration file would sit unused. Seen for real with the disk floor below.
- **The join token is a root-only file on the node**, sent over stdin: never an argument, an
  environment variable or `DRY_RUN` output.
- **The kubeconfig is copied to `config/local/`** with the server address rewritten from
  loopback to the primary's LAN address.

Settings chosen so hard rule 5 holds:

- k3s brings its own container runtime and leaves the host's Docker daemon alone.
- The bundled ingress and service load balancer are **disabled**: they would take ports 80/443
  on every node, which other services on these hosts may already use.
- The server is tainted so test pods do not land on the primary (`PRIMARY_SCHEDULABLE=1` lifts it).
- Each node is told its own address explicitly (multi-homed hosts otherwise guess).
- **Reserved resources per node.** The kubelet assumes it owns the whole machine; containers it
  did not start are invisible to it. Each node line therefore carries an optional reserve (CPU, memory)
  that is subtracted from what the scheduler may hand out. Default: 1 CPU, 2Gi — a placeholder
  until measured.
- **A disk floor on the primary** (`primary_min_free_disk`, default 5Gi). k3s's own rule is to
  evict pods below 5% free disk and to keep them out until 15% is free; on a large workstation
  disk that is over a hundred GB, and it took the registry down on the first lab. The floor
  replaces both numbers with absolute ones.
- Pod and service address ranges are configurable (`CLUSTER_CIDR=`, `SERVICE_CIDR=`) and
  `node-check` fails a node that already has an address inside them.
- Nodes are labelled `primary-facilitator/role=primary|test`; uninstall uses k3s's own scripts and
  touches nothing else.

**Not on Linux?** A macOS machine can be enrolled and checked (`role: ssh-only`) but cannot join
the cluster; it stays reachable over SSH as today.

## State

| Part | State |
|---|---|
| `primary-init`, `primary-check`, `primary-install-cli` | run for real |
| `node-add`, `node-enroll`, `node-check`, `node-list`, `node-forget` | run for real (`node-forget` against disposable hosts) |
| `cluster-init`, `cluster-join`, `cluster-services`, `cluster-registry`, `cluster-status` | run for real on a primary and four machines |
| A repeated `cluster-init` / `cluster-join` restarting k3s | written after the fact; the restart was done by hand the one time it was needed |
| `node-poweroff` | run for real: the four machines were shut down and left out of scheduling |
| `cluster-leave` (also with `FORCE=1`) | run for real, a running machine and a switched-off one |
| `cluster-destroy`, `node-reboot`, `node-resume`, `node-wake` | written; exercised with `DRY_RUN=1` and against disposable hosts only |

What real runs showed: `docs/findings/k3s-beside-docker.md`. The procedures, step by step:
`docs/runbooks/`.

## Open decisions

1. **A narrower sudo rule** than full passwordless sudo: only the k3s installer and
   uninstaller, once the command set is stable. Today the rule is all-or-nothing and opt-in.
2. **Is the primary always the k3s server?** A workstation that sleeps or fills its disk takes
   the control plane or the registry with it; running jobs continue, new ones cannot start.
   Alternative: a lab machine is the server and the primary only holds the kubeconfig.
3. **Test pods on the primary**: never by default (`PRIMARY_SCHEDULABLE=1` allows them). k3s
   applies a node's labels and taints only when it first registers, so changing this on an
   existing cluster needs the taint changed: `make cluster-init` does that (runbook 2).
4. **Default reserve** for hosts that also run unrelated services: 1 CPU / 2Gi is a guess.
5. **A password on the registry**, or binding it to the primary only.
