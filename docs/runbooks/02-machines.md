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

## Change what a machine keeps back — written

```sh
make node-reserve NODE=lab-host-b RESERVE_CPU=500m RESERVE_MEM=1Gi   # records it; give one value or both
make cluster-join NODE=lab-host-b                                    # applies it: restarts the agent there
``` Running jobs on that machine are not interrupted by an agent restart.

## Remove a machine from the cluster — written, not yet run for real

```sh
make test-status                         # nothing of yours should be running there
make cluster-leave NODE=lab-host-e       # drains, deletes the node, uninstalls k3s there
```

The machine stays enrolled and can join again. To remove access too:
`make node-forget NODE=lab-host-e` (removes the key and the sudo rule; asks to confirm).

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
