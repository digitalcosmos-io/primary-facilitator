# Finding: stages that build images starved the primary's disk, and the cluster with it

**Status: measured on a lab cluster of a primary and two test nodes (k3s with its datastore on
the primary's root disk, `docker:27-dind` in each job), on 2026-12-11; acted on by closing the
primary to stages with their own Docker daemon again (`primary_privileged_jobs = 0`). The open
points are at the end.** What happened when the primary, opened to such stages to use its idle
cores, took three runs of a disk-heavy stage at once.

## What was seen

- **The same step, much slower on the primary.** The stage builds two base images before it
  brings up a stack with three Postgres containers. The build step took 155–240 s on a test node
  in a dozen runs, and 786 s, 4465 s and 5654 s on the primary.
- **Two runs ended with no verdict.** In each, the Postgres containers hung at initdb's "syncing
  data to disk" until the stage's own 600 s health limit; the stage then took its stack down,
  which killed them: `exit=137 oom_killed=false`. The 137 was read as the cause; it was the
  teardown. One run took 6457 s to say no verdict.
- **The disk was busy, not fast.** From the first run's start until the last ended (about two
  hours), the primary's disk was 80–93 % busy while it wrote 0.5–8 MB/s; a request waited
  60–840 ms on average (`sar -d`, 10-minute intervals). CPU was 1–8 % busy, iowait 17–56 %;
  `/proc/pressure/io` "full" stood near 70 %.
- **The cluster slowed with it.** k3s keeps its datastore on the same disk: its "Slow SQL"
  warnings went from 2–5 an hour to 63 in the first hour of the overlap; one checkpoint of the
  datastore took 16.5 s. Every node's submission, scheduling and following goes through it.
- **The disk is fine idle, and slow to flush under concurrency.** Measured later, with nothing
  running:

  | | primary (older SATA SSD) | test node (two SATA SSDs, striped) |
  |---|---|---|
  | 1 GB written, flushed at the end | 723 MB/s | 509–555 MB/s |
  | 8 KB synced writes, one writer | 2.9 ms each | 1.8–4.6 ms |
  | 4 writers, 4 KB random, fdatasync each, 30 s | flush mean 7.5 ms, worst 1148 ms | mean 4.4 ms, worst 136 ms |
  | `make node-benchmark`: `disk_sync_write_iops` | 351 | 629–1030 |

  Image builds (layer commits sync the filesystem), Postgres initdb and the datastore all flush;
  three runs at once on one disk turned occasional one-second flushes into a queue.

## What was done

- The primary is closed again to stages that start their own Docker daemon
  (`primary_privileged_jobs = 0`, read at submission). Those stages go to the test nodes and
  wait there; the primary still takes stages without one.
- `docker_runs_per_node` and `node.<name>.docker_runs` (runbook 2) limit how many such runs a
  node takes at once, counted by the scheduler as a resource of the node; with the primary
  given 1, it can be opened to such stages again.
- `primary-facilitator queue` says why such a run never goes to the primary, and the container
  report of a red stage says that `exit=137` without `oom_killed` is most often the stage's own
  teardown, not the cause.

## What is still open

- **A preference is not a limit.** `stage.<name>.prefers = disk` already ranks the primary last
  (351 against 1030), but with the best node full the scheduler used it anyway, three runs at a
  time. How many such runs share one disk is now the operator's number; nothing keeps a
  disk-heavy stage off a node whose disk is measured too slow.
- **One run at a time was not measured.** The three runs overlapped within ten minutes, so
  whether the primary carries a single such run is not known.
- **The benchmark misses the tail.** `disk_sync_write_iops` is one writer's average; the stall
  was in the worst flushes under several writers. A measure of those would rank disks better.
- **A faster disk for the primary** (for k3s and the kubelet's job storage) would answer the
  question on the machine with the most idle cores; the drive's health was not read (SMART needs
  root).
