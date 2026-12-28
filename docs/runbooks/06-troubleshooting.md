# Runbook 6 — When something is wrong

By symptom. Each entry was met for real unless marked otherwise; the story behind it is in
`../findings/`.

## `primary-facilitator discover` says "not usable"

| Reason given | Do |
|---|---|
| `no cluster has been set up on this machine` | Runbook 1 |
| `stage <name> at size … fits no node this run may use, even an idle one: …` | The size asks more CPU or memory than any node offers with nothing running on it (the list gives what each offers). Give the stage a smaller size in the profile, ask for one with `--size`, or add a larger node. A run already waiting that no node can take shows `can never start` in `make test-queue`, and its follower cancels it |
| `[<run>] no node of the cluster can ever take this run; cancelling` or `waited <n> minutes for a node (max_queue_minutes); cancelling` | No verdict (93). The first: the stage's size or its node labels rule out every node; change the profile. The second: the cluster was busy for longer than `max_queue_minutes`; run again, or raise the limit |
| `this machine no longer has the address the cluster was formed on (…)` | The primary changed network: its cable is unplugged, or it is on wireless or another network. Plug it back in, or return to the network; the cluster answers again by itself and nothing needs re-installing. `make primary-check` shows the address it has now. Until then the consumer helper runs stages locally |
| `this machine has lost its routes to the nodes on the cluster's own network`, or in `make cluster-status`: `this machine has lost its route to N node(s)` — jobs on lab machines exit 90 with `Temporary failure in name resolution` | The primary's network interface went down and came back (cable, sleep, another network). The nodes look `Ready` but pods on them cannot reach pods on the primary. **(sudo)** `sudo systemctl restart k3s` on the primary; running pods are not affected. From `discover` alone, with `primary_schedulable = 1` and `make cluster-status` silent about routes: a version before the primary was left out of the count; update the installation |
| On a client: `the primary at … cannot be used: <cause>` | The cause starts with `network`, `host` or `auth`. `network`/`host`: check that the primary is on: no answer to `ping` from the client means it is off, asleep or off the network, and only switching it on helps (`make node-wake` never wakes the primary). It answers ping: runbook 8, the client's key. Until then the consumer helper runs stages locally and gives this line as its reason |
| `cluster-join`: `sudo: a terminal is required to read the password` | The join token on the primary is readable by root only, and `sudo` asks for a password; an agent session, or `!` in one, has no terminal to type it in. Run `make cluster-join NODE=…` in a terminal of your own. A changed reserve alone: on the node, set `system-reserved=` in `/etc/rancher/k3s/config.yaml` and `sudo systemctl restart k3s-agent` (the fleet key's sudo rule allows it); `make cluster-status` shows the new `ALLOC_CPU` |
| `could not put commit <sha> into …/state/sources/<project>: …` (exit 96, not prepared) | Before this was fixed, runs that started at the same moment (a pipeline's legs, two clients) collided on git's ref locks and all but one failed; the line ended with git's `failed to push some refs`. Publishing now takes one lock per project. A message that still appears quotes git's own cause: `refs/heads/x` against `refs/heads/x/y` is a branch name that is a directory of another (delete one in the project, the sources follow), a permission error is the ownership of `config/local/state/sources/<project>`. A client's push (`the primary … cannot be used`) and the primary's publish share that lock. `primary-facilitator doctor` on the primary checks every project's sources: a `FAIL … a push is refused while refs/….lock stands` is a lock a killed push left behind; remove the file it names |
| `the cluster does not answer` | `systemctl status k3s` on the primary; `sudo systemctl restart k3s` |
| `the cluster refuses this machine's credentials (state/kubeconfig)` | They last a year from when they were made. `make cluster-init` **(sudo)** on the primary restarts k3s, which renews its own, and copies them. `make primary-check` warns 90 days before; `make cluster-upgrade` renews them too |
| A bare `kubectl` shows nodes, namespaces or pods that are not the lab's (`namespaces "primary-facilitator" not found`) | The machine also holds another cluster's kubeconfig, and its current context points there. The `make` targets always pass this installation's kubeconfig; a hand-typed `kubectl` does not | `primary-facilitator kubectl …` (or `pf kubectl …`): kubectl on this installation's cluster only, whatever `KUBECONFIG` or the current context say; it refuses `--context` and `--kubeconfig` |
| `no test node is ready` | `make cluster-status`: its `machines:` lines name each machine's state and the fix. Machines off: `make node-wake`, or power them on and `make node-resume`. `SchedulingDisabled`: `make node-resume`; one held back by hand is named by it and put back with `make node-resume NODE=<name>`, the primary with `primary-facilitator kubectl uncordon <its node>` (runbook 5) |
| `the image registry on this machine is not answering` | Next section |
| `this project has no .primary-facilitator/project.conf and no local profile` | Runbook 3, stage A |
| `the project's manifest turns the facilitator off` | `enabled = 0` in the manifest: intended |

## A machine is slower than it was

`make cluster-usage` names it: `slowed-by-heat-to-N%` on a hot machine (clean it, check its fan and
airflow), `clock-held-at-N%` on a cool one. The second is a limit nobody lifted. Met: the
distribution's updates restarted `thermald` while it held the clock down for heat; the new one took
50 % for the normal state, and the node ran at 2.2 of 3.7 GHz for two days, every stage half as long
again. On that machine:

```sh
cat /sys/devices/system/cpu/intel_pstate/max_perf_pct     # below 100 on a cool machine
sudo systemctl stop thermald
echo 100 | sudo tee /sys/devices/system/cpu/intel_pstate/max_perf_pct
sudo systemctl start thermald
```

Running jobs go on. If the number is 100 and the note stays, the limit is `scaling_max_freq` under
`/sys/devices/system/cpu/cpu*/cpufreq/`; somebody may have set it on purpose. Then watch the
temperature under load: the clock was lowered for a reason.

## The cluster is usable and a project's work still runs locally

| What you see | Cause | Do |
|---|---|---|
| The project's verify prints `[primary-facilitator] … running locally (…)` | The reason is in the brackets: uncommitted changes, the level, the stage marked `never` | Commit first; `primary-facilitator.sh status <stage>` in the project names what decided it |
| Nothing is printed at all, and `status` shows no new run | The command the session ran does not go through the helper | `primary-facilitator project audit` in the project lists every verification target that starts containers without it (runbook 3, stage E) |
| A run refuses with 94 where a local run was expected, and no settings file sets a level | `PRIMARY_FACILITATOR_MODE` or `PRIMARY_FACILITATOR_OFFLOAD` is in the environment of a session started while a settings file still set it; removing it from the file does not reach a running session | Start the session again; `env \| grep PRIMARY_FACILITATOR_` in it shows the value |
| The cluster ran nothing for hours while one machine was busy | The branches under test were cut before the project's trunk sent its stages away, or the suites that load the machine start containers and have no stage | Bring the trunk into the branch; a stage with `inner_docker = 1` for the suite (runbook 3, stage C) |
| A stage that passed for a commit runs again, and you expected `verdict reused` | The line before the run says why: `that verdict is not reused: …` names the runner image the pass was reached with and the current one, a stage changed in the profile, `--fresh`, `verdict_reuse = off`, or a log no longer kept | A new image each time (`make image-build` before every run) means no pass is ever reused: build the image when its inputs change. A verdict written before this line existed does not know its image, and says so |
| A run answers `verdict reused` and you wanted it run again (a flaky pass, a change outside the commit) | The stage passed for this commit before, with this image and this stage | `primary-facilitator run <stage> --fresh`; for good, `verdict_reuse = off` in `cluster.conf` |
| `left in /work/checkout what a container wrote there as another user` at the end of a log | A container the stage started (a stack with the checkout bind-mounted) wrote files as root | Nothing: it does not change the verdict, and the job's work directory goes with its pod. Before this was handled, such a stage ended with exit 1 after it had passed |
| In a stage with its own Docker daemon, downloads from the internet stall and time out in a build or a container, though the node itself downloads fine | Before this was handled, that daemon's networks used packets of 1500 bytes inside a pod whose network takes 1450 | Nothing now: the daemon and every network it makes take the pod's size (`docker network inspect` shows `com.docker.network.driver.mtu`). If a stage sets its own network's MTU, it must not exceed the pod's (`cat /sys/class/net/eth0/mtu`) |
| Every run of a stage downloads all its dependencies again | Nothing of a job is kept by default | `stage.<name>.cache` for the package managers' caches (runbook 3, C3c). To empty them: on the node, remove `/var/lib/primary-facilitator/cache/<project>/<stage>` while no run of the stage is there |
| A stage with its own Docker daemon fails with `Error response from daemon: container … is not running`, or a container stops with no message | A container of the stage ended under it, most often killed for memory | At the end of a red stage the log lists `containers of this stage that ended badly`: each name, how it ended (`oom`, `exit=137`), its state and memory limit and its last 20 lines, also for one the stage removed. Raise that container's share (runbook 3 C3b) or the stage's size; "no container of this stage ended badly" means the failure is the stage's own |
| A stage with its own Docker daemon is killed for memory (`oom`, `exit=137` at the end of its log) where an earlier version ran it green | Its containers now count against the job's memory: before, they ran outside the pod's limits, unseen (`docs/findings/inner-docker-limits.md`) | Make the containers' limits add up to no more than `PRIMARY_FACILITATOR_DOCKER_MEMORY_MB` (runbook 3 C3b), or give the stage a larger size; `inner used:` in the log is what the stack took |
| The job's Docker daemon logs `the stage containers could not be kept under this pod and run outside its limits` | The node has cgroup v1, or its cgroup tree is not writable from a privileged container | The stage runs as before, unlimited; `make cluster-usage` shows the load it adds. Move the node to cgroup v2 (Ubuntu LTS has it by default) |
| A suite is as slow on a node as it was locally | Its container keeps a limit and a worker count written for a small machine | Make both follow `PRIMARY_FACILITATOR_CPUS` (`docs/findings/a-consuming-session-observed.md`) |

## The registry does not answer

`make cluster-status` ends with `registry: deployed but not answering`, usually with
`warning: <primary> reports DiskPressure`.

1. `make primary-check` — the `disk` and `disk-floor` rows say which case this is.
2. **Disk nearly full**: free space (runbook 5, "Disk on the primary").
3. **Space was freed and it still does not come back**: k3s's own rule keeps pods out until 15%
   of the disk is free. Apply the absolute floor: `make cluster-init` **(sudo)**.
4. **`disk-floor`: "in the k3s configuration but k3s has not been restarted"**:
   `sudo systemctl restart k3s`.
5. Wait a few minutes; `make cluster-status` should end with `registry: up`.

Nothing has to be rebuilt: the stored images are still on disk.

## A run stays "waiting" or "pending"

- `make test-queue` (on a client `primary-facilitator queue`) says it in plain words: the run's
  place, what it waits behind and for about how long, the node it is expected on, and the nodes
  it can never go to with why (the primary closed to a stage with its own Docker daemon while
  `primary_privileged_jobs = 0`; the stage's `node_label`; a node smaller than the stage's
  size). A follower says the
  same on its `in the queue:` line, again every ten minutes. `the node takes N run(s) with their
  own Docker daemon at once`: the operator's `docker_runs_per_node` (runbook 2), not the node's
  size, holds it. The time is an estimate from the
  usual time of the stage's recorded runs on that node (of the same shard, for a stage cut into
  shards; of any node until there are three). `Insufficient cpu` / `memory` from the scheduler:
  nothing is free at that size; it starts when something finishes, or run it with `--size`
  smaller.
- `node(s) were unschedulable`, or `… (out of scheduling) could take it` in the queue: the
  machines were powered off and are on again, or held back by hand — `make node-resume`
  (`auto_resume = 1` does it within a minute for those `node-poweroff` took out, runbook 5); one
  held back by hand needs its name, `make node-resume NODE=<name>`.
  `(not ready)`: switch the machine on first (`make node-wake`). Until then `capacity` and
  `test-queue` show them with nothing free.
- `ErrImagePull` / `ImagePullBackOff`: the run is cancelled by itself after two minutes
  (exit 93). The registry is down, or the machine has no mapping to it: `make cluster-registry`.

## Exit 90 — the commit could not be fetched

- The commit exists only in a checkout the primary does not have: a job fetches from the
  primary's repository (or from the code host, with `pipeline_source = pushed-ref`).
- `Connection refused` on every run: the source service is not running —
  `kubectl --kubeconfig config/local/state/kubeconfig -n primary-facilitator-<project> get pods`, then
  `make project-sync PROJECT=<project>`.
- A single refusal in the first seconds is normal and retried: the log says
  `fetched the commit on try 2`.
- Before each run, the facilitator updates the project's namespace and source service (`resourcequota/runs configured`,
  `deployment.apps/source configured`, "old replicas pending termination") on nearly
  every run, and jobs sometimes cannot find their commit: the primary is older than the
  change that serves one repository per project (`config/local/state/sources/<project>`) to
  both clients and runs on the primary. Update the primary's clone; the next run prepares the
  project once more, then no more until the manifest or the image changes.
- Ctrl-C on `primary-facilitator run` stops following, not the run: `primary-facilitator wait
  <id>` picks it up, `stop <id>` stops it.
- `refused: <run>: …` from `primary-facilitator stop` — the run belongs to another session (named
  in the line), or none was recorded with it: it was submitted before 0.2.7, or from a client whose
  own installation is older and sends no session (`git pull` in its clone; such a run says `recorded
  with no session and no branch` when it is submitted). `make test-cancel
  RUN=<id>` on the primary stops it whoever started it.
- `[<id>] stopped by primary … followed by nobody` (exit 97) — the run still waited for a node and
  the command that asked for it had been gone for `abandoned_minutes` (`config/local/cluster.conf`,
  60; 0 turns it off), or for `replaced_minutes` (10) while `… tests a newer commit of its
  branch`, named in the line, takes its place. Nothing had run. The primary's own follower of the run does this, so after a
  restart of the primary the runs submitted before it are not collected.

## Exit 93 — no verdict

The line before it says which:

- `ran out of memory at this size` — it was already tried again at the next size up, if there is
  one and you did not name the size. Then: raise the stage's memory in the profile, or add a
  larger size.
- `exceeded the stage's time limit` — `stage.<name>.timeout_minutes` for that stage, or
  `timeout_minutes` for the whole project, in the profile.
- `the job's image cannot be pulled` — see "A run stays waiting".
- `the run no longer exists` — its machine went away, or it was deleted without `cancel`. A run
  stopped with `cancel` ends as `cancelled by <client or primary> at <time>`, `CANCELLED`, exit
  130, not 93; its mark is kept a week under `config/local/state/cancelled/<project>/`. A run
  that ended `FAILED with exit code 137` with no such line was killed by something else: its
  machine, or someone deleting its job by hand. (A container of the stage listed with
  `exit=137 oom_killed=false` is another thing: most often the stage's own teardown after it
  gave up; its reason is in the stage's lines above.)
- `the cluster did not answer for half an hour` — the primary's k3s was down that long. A
  shorter break (`make cluster-init` restarts it for under a minute) is waited through, and the
  run keeps its own verdict. Its job may still have finished: `make test-wait RUN=<id>` reads its
  code, keeps its verdict and records it, while the job is kept (`run_ttl_hours`).
- `ended without an exit code: pod gone`, from a version before the cluster's silence was told
  apart from a pod gone: the same, `make test-wait RUN=<id>`.

## A run is alive, uses no CPU, and never ends

A test suite waiting for a helper process it tried to stop. Inside a job, a process must be
able to signal its own children; the stage container is configured for that. If you see it
again (a `timeout` process older than its own limit), check that the job's runner container
carries `appArmorProfile: Unconfined` (`primary-facilitator run <stage> --dry-run` prints the job).

## A check passes locally and fails in a job

Almost always something a fresh clone does not have: history (`fetch_depth = 0`), other
branches (`fetch_refs`), a signed-in code-host command, a gitignored input. Runbook 3,
stage A, "Expect some checks to fail".

## A new image does not reach the jobs

`primary-facilitator run` checks the image before every run. With `make test-run`, build and push yourself:
`make image-build image-push PROJECT=<project>`.

## A machine shows `NotReady`

`make node-check NODE=<name>`. If it answers: on the machine, `sudo systemctl restart k3s-agent`
and `sudo journalctl -u k3s-agent`. If it does not: runbook 2, "A machine is dead or unreachable".

## A run is in the benchmark record twice

Two followers of one run (a client waiting and the primary's own follower) each wrote its line:
before the record took turns with `flock`, the `mkdir` of uutils (Ubuntu 26.04) let both in.
New runs are written once. To drop the doubled lines already there, keeping the first of each:

```
f=config/local/state/benchmarks/<project>/runs.tsv
cp "$f" "$f.bak" && awk -F'\t' 'NR == 1 || !seen[$2]++' "$f.bak" >"$f"
```

The summary file is written again with the next finished run; `make project-benchmark` shows
it now without writing it.

## A command printed nothing useful

Run it again with `DRY_RUN=1` to see what it would do, and `make help` for what exists.
