# Runbook 2 — Add, remove or replace a machine

The cluster can change size while it is in use. Background: `../implementation-plan.md` →
"Growing and shrinking the cluster".

## Add a machine — proven

```sh
make node-add NAME=lab-host-e ADDR=192.0.2.15 SSH_USER=agent
make node-enroll NODE=lab-host-e SUDO_RULE=1
make node-check NODE=lab-host-e          # must say ready
make cluster-join NODE=lab-host-e        # joined and Ready
make cluster-status
```

Other machines are not contacted. The registry mapping is written by `cluster-join`; nothing
else is needed. New capacity is used by the next run.

## What the machines are doing right now

```sh
make cluster-usage            # NODE=<name> for one machine
```

One line per recorded machine and one for this machine: CPU and memory that running jobs have
reserved (from the cluster) next to load, memory in use, swap, hottest sensor and fan speed
(read over SSH). Read-only. The NOTE column says `swapping` above 1 GB in swap, `overloaded`
when load exceeds the processor count, `hot` from 85 C, `no-fan-reading` when a hot machine has
no fan to read (the controller `node-fan` drives, else any sensor chip's; a stopped fan would not
show: look at the machine), `slowed-by-heat-to-N%` and `clock-held-at-N%` when its clock is held
below its full speed (runbook 6), and `busy-outside-the-cluster` when a
machine is working although no job has reserved anything there (not in the minutes after a run
ends, while its load only fades). `make cluster-status` and
`make test-queue` show only the reserved side. `make cluster-report` puts this table, the queue and
the last days' runs on one page (runbook 4).

## Prepare, survey, cool — proven on four machines

One command each; all gather their results here on the primary under
`config/local/state/nodes/`.

| Run | Does | You should see |
|---|---|---|
| `make node-prepare` | Installs the measuring tools (`node_tools`) and one start-up unit on each machine: it loads the fan controller's driver where there is one and sets the processor governor (`node_cpu_governor`, default `performance`). Needs the sudo rule. `UNDO=1` removes the unit | Per machine `prepared (governor: …)` |
| `make node-survey` | Read-only: model, processor, memory, governor, disk, hottest sensor, fans, tools | One table; `UP no` for a machine that did not answer |
| `make node-fan` | Read-only: fan speed, its lowest speed now, its idle value, its maximum, the hottest sensor | One line per fan; `no fan this tool can drive` for other hardware |
| `make node-fan LEVEL=work` | Raises the lowest fan speed by `fan_work_percent` of the way from idle to maximum | `floor 1200 -> 1620 rpm` |
| `make node-fan LEVEL=idle` | Puts back the value the machine had before | `floor 1620 -> 1200 rpm` |

- **What fan control is**: only the *lowest* speed is raised. The machine's firmware keeps
  deciding everything above it, so a hot machine still speeds its fan up by itself. Supported
  today: Apple hardware through the `applesmc` driver. On anything else the command changes
  nothing and says so.
- **Automatic**: with `fan_auto = 1` in the configuration, `test-run` and `pipeline-run` raise
  the fans before work starts and restore them when no run is left.
- **Why the governor**: seen on one machine, the default governor held a single thread at low
  speed: one core measured 439 before and 1141 after `performance`. It costs more power when
  idle. Set `node_cpu_governor =` (empty) to leave machines alone.
- A restart of a machine puts its fan back to its own default; the unit re-applies the governor.

## Measure a machine — proven on four machines

Needs `sysbench` and `fio` on the machine: `make node-prepare` installs them. The benchmark
itself installs nothing and names what is missing. The network is measured only when
`iperf3` is on both the machine and the primary and port 5201 is open.

| Run | You should see |
|---|---|
| `make node-benchmark` (or `NODE=<name>`) | Per machine `measuring (about a minute)`, then a table |
| `make node-benchmark SHOW=1` | The recorded table, without measuring |

`CPU_1` is one core (best of three short runs on different cores), `CPU_ALL` every core, `REL_1`
one core against the fastest machine (= 100). `SYNC_IOPS` is small synchronous writes, what a
database feels; `READ_IOPS` random reads. It writes one 128 MB file under `/var/tmp` and
removes it.

**Measure an idle machine.** A line ending `(machine was busy: …)` means it was loaded or
swapping, and the numbers undersell it: stop what runs there and measure again. The results are
used by `make pipeline-plan` (runbook 7).

## Let the primary take test jobs — written, the manifest checked against the cluster

The primary takes none by default. It is often the largest machine, and it can take jobs after
the test nodes: a job goes to a test node while one has room, and to the primary when they are
full. In `config/local/cluster.conf`:

| Setting | Default | What |
|---|---|---|
| `primary_schedulable` | `0` | `1`: test jobs may run on the primary, after the test nodes. Pipelines stay on their nodes |
| `primary_reserve_cpus`, `primary_reserve_memory` | `2`, `4Gi` | What no job is offered there: the control plane, the registry, the followers of runs, and you |
| `primary_privileged_jobs` | `0` | `1`: a stage that starts containers may run there too. Its privileged Docker daemon can take over the machine, its credentials and every secret: only for clients you would give a login on the primary (`SECURITY.md`) |

Then `make cluster-init` **(sudo)**. It **restarts k3s on the primary**: the cluster's API is gone
for under a minute, jobs on the test nodes run on, and whatever follows them reconnects. It
writes the reserve and the registry mapping (a job there pulls its image by the registry's name
as on a node), and takes the taint the primary was made with off the node, since k3s keeps a
node's first taints whatever its configuration says later. Back to `0` and `make cluster-init`
puts it on again, and a test job still on the primary is evicted.

Check: `make cluster-usage` gives the primary's row a `RESERVED` column; `primary-facilitator
capacity` lists it among the nodes, says on its own line which node it is, and names it for
every stage it is closed to (`<stage> never runs on <node>: it starts containers …`). With the setting at `1` but `make cluster-init` not run again, the primary
still carries the taint and is counted nowhere.

## Limit the runs with their own Docker daemon a machine takes at once — written

A stage that starts containers (`inner_docker = 1`) builds images and starts databases in its
job, and all of it is written to the machine's one disk. CPUs and memory can leave room for
three such runs on a machine whose disk carries one: on the primary that starved the disk, and
the cluster's own datastore with it (`docs/findings/a-primary-disk-under-builds.md`).

| Setting, in `config/local/cluster.conf` | Default | What |
|---|---|---|
| `docker_runs_per_node` | `0` | How many such runs any machine takes at once; `0` is no limit |
| `node.<name>.docker_runs` | — | One machine's own number (`node.lab-host-a.docker_runs = 1`); `0` is no limit there |

Nothing to restart: the next submission writes each machine's number on its node
(`primary-facilitator/docker-runs`, a resource the scheduler counts as it counts CPUs) and every
such job asks for one. `DRY_RUN=1` on a run shows the node changes it would make. A run over the
number waits, and `primary-facilitator queue` says why: `the node takes 1 run(s) with their own
Docker daemon at once`. A stack kept for a client counts too.

To let the primary take such stages again without the old risk, give it a number of its own
with `primary_privileged_jobs = 1` (above): `node.<the primary>.docker_runs = 1`.

## Change what a machine keeps back — written

```sh
make node-reserve NODE=lab-host-b RESERVE_CPU=500m RESERVE_MEM=1Gi   # records it; give one value or both
make cluster-join NODE=lab-host-b                                    # applies it: restarts the agent there
``` Running jobs on that machine are not interrupted by an agent restart.

## Remove a machine from the cluster — proven, for a running machine and one that is off (`FORCE=1`)

```sh
make test-status                         # nothing of yours should be running there
make cluster-leave NODE=lab-host-e       # drains, deletes the node, uninstalls k3s there
```

The machine stays enrolled and can join again. To remove access too:
`make node-forget NODE=lab-host-e` (removes the key and the sudo rule; asks to confirm).

**To leave nothing of this tool on the machine**, remove the start-up unit of `node-prepare`
**before** `node-forget`, while the primary can still reach it:

```sh
make cluster-leave NODE=lab-host-e
make node-prepare NODE=lab-host-e UNDO=1     # the unit goes; the governor returns at the next start
make node-forget NODE=lab-host-e
```

Met for real: after `cluster-leave` and `node-forget` alone, the machine still had
`primary-facilitator-node.service` enabled and an empty `/etc/rancher/node`, and the primary could
no longer reach it to remove them. Then, as root on the machine:

```sh
systemctl disable --now primary-facilitator-node.service
rm -f /etc/systemd/system/primary-facilitator-node.service && systemctl daemon-reload
rm -rf /etc/rancher /var/lib/rancher         # left by the k3s uninstaller
```

The measuring tools (`node_tools`) stay installed; remove them with the package manager if
nothing else uses them. To make the machine a client of the cluster instead: runbook 8.

## A machine is dead or unreachable — written, tested against a stopped host

`make cluster-leave` refuses a machine it cannot reach, because it could not uninstall k3s
there. To take it out of the cluster anyway:

```sh
make cluster-leave NODE=lab-host-e FORCE=1    # deletes the node from the cluster, contacts nothing
```

Runs that were on it end without a verdict (exit 93): submit them again. If the machine comes
back, `make cluster-leave NODE=lab-host-e` once more uninstalls k3s there, or
`make cluster-join NODE=lab-host-e` brings it back. If it is gone for good, also remove its
`node` line from `config/local/cluster.conf`.

## Replace a machine under the same name

Remove the old one as above, then `make node-forget` (it drops the old host key, so the new
machine is not mistaken for it), then add the new one from the top of this runbook.
