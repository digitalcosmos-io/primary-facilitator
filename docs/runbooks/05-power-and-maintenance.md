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

**Do not skip the resume**: a machine that was powered off stays `SchedulingDisabled` and gets
no runs until `node-wake` or `node-resume` has put it back.

## Restart every machine — written, not yet run for real

```sh
make node-reboot                # or NODE=<name>; waits for each to come back, then resumes it
```

## The primary was restarted or was off

k3s starts with the machine. While it was off, running jobs continued and nothing new could
start. Afterwards: `make cluster-status`, and `primary-facilitator discover` from a project.

## See what state every machine is in

`make cluster-status` prints a `machines:` line and, under it, one line per machine that is not
simply working, each with the command that fixes it: powered off, joined but not answering,
out of scheduling, recorded but not joined, in the cluster but not recorded.

## Change a cluster setting

1. Edit `config/local/cluster.conf`.
2. For a setting of the primary: `make cluster-init` **(sudo)**. For a node's reserve:
   `make cluster-join NODE=<name>`.
3. Both restart k3s where they run, at the version the cluster already has. **The restart is
   what applies the setting** (written; the one time it was needed it was done by hand with
   `sudo systemctl restart k3s`).
4. `make primary-check` reads the running k3s, not the file: it says if a setting is written
   but not applied.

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

The archive is as sensitive as what it holds. To restore on this machine:
`tar -xzf <archive> -C config`.

## Verify this repository after changing it

```sh
make dev-verify                 # lint, the knowledge graph, every test — locally
```
