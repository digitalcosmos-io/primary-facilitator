# Runbook 5 — Power and maintenance

## Switch the lab off — written, not yet run for real

```sh
make test-queue                 # nothing should be running
make node-poweroff              # every cluster node; never the primary. Asks to confirm
```

It refuses while runs execute on a machine (`FORCE=1` overrides and loses them). Each machine
is taken out of scheduling first.

## Switch it on again

Power the machines on by hand (there is no wake-on-LAN command). When they are up:

```sh
make node-resume                # waits for Ready, puts each back into scheduling
make cluster-status
```

**Do not skip `node-resume`**: a machine that was powered off stays `SchedulingDisabled` and
gets no runs until then.

## Restart every machine — written, not yet run for real

```sh
make node-reboot                # or NODE=<name>; waits for each to come back, then resumes it
```

## The primary was restarted or was off

k3s starts with the machine. While it was off, running jobs continued and nothing new could
start. Afterwards: `make cluster-status`, and `primary-facilitator discover` from a project.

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
- `docker system df` — what Docker holds; build cache and unused images are usually the bulk.
- The floor is `primary_min_free_disk` (default 5Gi). Below it k3s stops its own pods on the
  primary, the registry first. A cluster set up before the floor existed uses k3s's own rule
  instead — stop below 5% free, do not resume until 15% is free — until step 2 above is run.

## Keep a copy of the local configuration

`config/local/` holds the fleet key, the cluster credentials and the profiles. Losing it means
enrolling every machine again. Copy it somewhere private; it is never committed.

## Verify this repository after changing it

```sh
make dev-verify                 # lint, the knowledge graph, every test — locally
```
