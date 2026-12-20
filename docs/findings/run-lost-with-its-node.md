# A run lost with its node

Measured on a lab of a primary and two test nodes, one `inner_docker` stage of about 6 minutes.

## What was tried

The node a run was on was rebooted with `make node-reboot FORCE=1` while the run was going.

| Reboot | Result |
|---|---|
| Cordoned, not drained (before) | The machine went down under the run: its containers were killed, exit 255. The job's `podFailurePolicy` rule "any non-zero exit fails the job" ended it at once: **FAILED, exit 255**, no retry. A client reads that as the code being broken. |
| Cordoned and drained (now) | The pod was evicted, the job started the run once more as a new pod on the same node once it was back, and the follower said `lost with its node (…): started once more as <pod>` and followed it: **PASSED in 391 s**. |

## Open

- A power cut or a crash cannot be drained: the run ends as 255, a failure of the code. A run
  whose node restarted during it should end as 93, no verdict; not built.
- Seen once, with one run; not with several runs on the node, nor a stack kept on it.
- Not yet tried on a real cluster: the follower cancelling a waiting run that no node can ever
  take (`can never start`), and `max_queue_minutes` cancelling a long wait. Both are tested
  against made-up cluster data only.
- The queue's line for a node the primary is closed to says `primary_privileged_jobs = 0` even
  when the setting is 1 and the primary does take such runs (`scripts/queue.py`, `never_reason`):
  the reason is fixed text, not read from the setting.
