# Runbook 5 — Power and maintenance

## Switch the lab off — proven

```sh
make test-queue                 # nothing should be running
make node-poweroff              # every cluster node; never the primary. Asks to confirm
```

It refuses while runs execute on a machine (`FORCE=1` overrides and loses them). Each machine
is taken out of scheduling first.

## Switch it on again

```sh
make node-wake                  # wake-on-LAN, waits for each machine, puts it back into scheduling
make cluster-status
```

`node-wake` is **written, not yet run for real**. It needs two things: the machine's hardware
address, which `make node-check` records while the machine is on (so run that once before you
first switch the lab off), and wake-on-LAN enabled in the machine's firmware and for its
network card. A machine that does not answer within three minutes is named; switch it on by
hand, then:

```sh
make node-resume                # waits for Ready, puts each back into scheduling
```

A machine switched on by hand and not resumed is put back by itself (`auto_resume = 1`, the
default) when a run is submitted, once a minute while one waits, and when `discover` finds no node
ready: once it is Ready on another boot than the one `node-poweroff` ended (written, tested
against a scripted cluster, not yet through a real power-off). Until then it is
`SchedulingDisabled` and gets no runs. With `auto_resume = 0`, or for a machine powered off by a
version before this one, only `node-wake` or `node-resume` puts it back. To keep a machine out,
hold it by hand: `primary-facilitator kubectl cordon <node>` after it was resumed.

A machine held by hand stays out until someone names it: `auto_resume` and a bare
`make node-resume` leave it, and `node-resume` prints its name with the command that puts it
back, `make node-resume NODE=<name>`. The primary is no recorded machine, so that command cannot
name it: `primary-facilitator kubectl uncordon <its node>`. `make cluster-status` shows both
cases (met: every node held by hand before an upgrade and a restart of the primary, and nobody
put them back, so `discover` said `no test node is ready` with all three machines up).

## Restart every machine — written, not yet run for real

```sh
make node-reboot                # or NODE=<name>; waits for each to come back, then resumes it
```

`node-reboot` and `node-poweroff` drain each node first (2 minutes at most). A run still on it
(only with `FORCE=1`) is evicted and started once more on another node or when this one is back
(runbook 4); a second loss ends it as 93. Without the drain a run dies with the machine, exit
255, which reads as a failure of the code. A power cut or a crash cannot be drained: that run
ends as 255 too (no retry; see `docs/findings/run-lost-with-its-node.md`).

## The primary was restarted or was off

k3s starts with the machine. While it was off, running jobs continued and nothing new could
start. Afterwards: `make cluster-status`, and `primary-facilitator discover` from a project.

The primary's own followers of the runs ended with it. The next `run` or `status` of the project
starts them again for every run still on the cluster, so their results are recorded and their logs
kept. Do it within a day: the cluster drops an ended run after that.

## See what state every machine is in

`make cluster-status` prints a `machines:` line and, under it, one line per machine that is not
simply working, each with the command that fixes it: powered off, joined but not answering,
out of scheduling, recorded but not joined, in the cluster but not recorded.

## Change a cluster setting

1. Edit `config/local/cluster.conf`.
2. For a setting of the primary (letting it take test jobs among them: runbook 2): `make cluster-init` **(sudo)**. For a node's reserve:
   `make cluster-join NODE=<name>`.
3. Both restart k3s where they run, at the version the cluster already has. **The restart is
   what applies the setting** (written; the one time it was needed it was done by hand with
   `sudo systemctl restart k3s`).
4. `make primary-check` reads the running k3s, not the file: it says if a setting is written
   but not applied.

## Upgrade k3s — written, run once for real with nothing to do

```sh
make test-queue                              # nothing should be running
make cluster-upgrade DRY_RUN=1               # the version it would go to, and the steps
make cluster-upgrade                         # or K3S_VERSION=v1.X.Y+k3sN; asks to confirm (CONFIRM=yes)
make cluster-status
```

Without `K3S_VERSION` the target is `k3s_version` from `cluster.conf`, else what `k3s_channel`
(default `stable`) points at now. It fetches a fresh installer, upgrades the server on this
machine **(sudo)**, then each test node in turn: out of scheduling, drained, upgraded, checked
Ready at the new version, back into scheduling. A cluster already at the version is told so and
left alone.

- It refuses a lower version, and a step of more than one minor version (Kubernetes supports
  one at a time): go through each minor version in turn.
- It refuses while runs execute or stacks are kept for clients; `FORCE=1` goes on and loses
  them.
- A node that is off or not answering is passed over and named; run `make cluster-upgrade`
  again when it is back. A node that fails to come back stops the upgrade there and stays out
  of scheduling; `primary-facilitator kubectl uncordon <name>` after fixing it, or run the
  upgrade again.
- A node joined later with `cluster-join` gets the version recorded by the upgrade.
- The operating system and kernel are not upgraded by this tool: `sudo apt full-upgrade` on the
  machine, then `make node-reboot NODE=<name>`.

## Disk on the primary

The registry and the control plane live on the primary's disk.

- `make primary-check` — the `disk` row.
- `make image-prune` — removes older runner images of a project from this machine.
- `make image-prune-commits PROJECT=… DRY_RUN=1`, then without `DRY_RUN` — names, then removes,
  a project's per-commit image tags in the registry whose commit is older than
  `image_commit_days` (7; `KEEP_DAYS=` for one call). A commit found neither in the checkout nor
  among the commits clients sent is kept unless `REMOVE_UNKNOWN=1`. The disk is freed only by
  the registry's garbage collection: add `GC=1` at a moment no run is pushing images.
- `docker system df` — what Docker holds; build cache and unused images are usually the bulk.
- The floor is `primary_min_free_disk` (default 5Gi). Below it k3s stops its own pods on the
  primary, the registry first. A cluster set up before the floor existed uses k3s's own rule
  instead — stop below 5% free, do not resume until 15% is free — until step 2 above is run.

## Keep a copy of the local configuration

`config/local/` holds the fleet key, the cluster credentials, the profiles and any project
secrets. Losing it means enrolling every machine again. It is never committed.

```sh
make primary-backup TO=/path/outside/this/repository   # one private archive, mode 600
```

The archive is as sensitive as what it holds; it leaves out the run logs and the installer
cache. To restore on this machine: `make primary-restore FROM=<archive> SAME_MACHINE=1` (the
cluster is kept); on a new primary, runbook 8, "Move the primary". The registry's images are
not in it: after a re-form, `make image-mirror AGAIN=1 PROJECT=…` puts the mirrored ones back
from this machine's copies.

## Verify this repository after changing it

```sh
make dev-verify                 # lint, the knowledge graph, every test — locally
```
