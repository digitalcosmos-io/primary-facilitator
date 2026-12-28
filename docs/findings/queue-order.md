# The order of waiting runs

On a lab in use a run waited 57 minutes while one of the same stage, size and priority, submitted
four minutes later, took the place that came free first.

## Cause

The scheduler orders waiting pods by priority, then by a timestamp, and sets that timestamp to now at
every try that finds no room (`AddUnschedulableIfNotPresent`, Kubernetes 1.37). Among runs of one
priority the one tried last is therefore last, however long it has waited.

In the records of that lab, 103 of 1223 runs started after a later run of the same stage and size.
Some of those have other reasons (another priority, a run submitted again), which the records do not
tell apart.

## What was measured

k3s v1.37.3 without an agent, on pretend nodes: on each a run of 3 CPU, an older and a newer run of
4 CPU waiting for its place, and small pods coming and going. 20 nodes per case.

| | Newer run got the place |
|---|---|
| Same priority class | 12 of 20 |
| Same class, retry pause (`podMaxBackoffSeconds`) 1 s instead of 10 s | 9 of 20 |
| Older run one priority point higher | 0 of 20 |
| Both | 0 of 20 |

The same with the newer run submitted 0.5 to 6 seconds before the place came free, 40 nodes per case:

| | Newer run got the place |
|---|---|
| Same priority class | 22 of 40 |
| Same class, retry pause 1 s | 15 of 40 |
| Older run one priority point higher | 0 of 40 |
| Older run higher, retry pause 1 s | 1 of 40 |

Eight runs submitted with `test-run` for one place, small pods coming and going every second or two:
they started as 1 8 7 6 5 4 3 2 before the change and as 1 8 2 3 4 5 6 7 with it.

## What was built

A run is submitted with a priority class one below the lowest that waits in its band
(`queue_rank` in `scripts/test.sh`): `primary-facilitator-new-999`, `-998`, …. No setting of the
scheduler is changed.

## Open

- A run submitted seconds before a place comes free can still take it (run 8 above, and 1 of 40): a
  run that was just refused pauses for up to 10 s before its next try, and a new one does not. A
  shorter pause did not remove it.
- Two runs submitted within the same moment by two callers can get the same rank, and then have no
  order between them.
- The ranks start again at 999 only when nothing of that priority waits. After 999 submissions
  without such a moment, new runs take the plain class, without an order between them.
- A smaller run may still start before a larger one that waits: nothing is held free for the larger.
