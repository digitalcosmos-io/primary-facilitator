# Changelog

Notable changes per version. The contract number of the `primary-facilitator` interface changes only when a
project written against the old one would break; it is stated with each version.

## Unreleased (contract 1)

- **`make cluster-report` says how the cluster is doing and has done**: the machines and the queue now,
  then the recorded runs of the last 72 hours (`HOURS=`): pass rate, times and waits per day, stage and
  node, and the failed runs grouped by what failed first in their log. A failure is marked
  `INTERMITTENT` when the same commit also passed that stage. It answers from the record when the cluster
  does not.
- **Runs of one priority start in the order they were submitted.** The scheduler resets a waiting
  run's age at every try that finds no room, so a newer run of the same size got the free place about
  as often as the older one. Each run now has a rank within its priority; only one submitted seconds before a
  place comes free can still slip ahead. It takes
  effect once the runs waiting when this version is installed have started
  (`docs/findings/queue-order.md`).
- **`make cluster-usage` says when a machine's clock is held down**: `slowed-by-heat-to-N%`, and
  `clock-held-at-N%` on a cool machine, where it is a limit nobody lifted. Runbook 6 has the cause
  met and the fix.
- **A run's jobs use the image prepared for its own commit.** The project's image is one file for
  all its branches, read again for each job: a request from a branch with another toolchain could
  change it under a run, a later wave, a retry or a run submitted again.
- **Runs in flight at a restart of the primary are recorded.** Its followers ended with it and
  nobody recorded the verdict; the next `run` or `status` now starts them again.
- **A run killed for memory is always tried at the larger size.** When the primary's own follower saw
  it first and removed the job, the command that submitted it found the run gone and gave up with 93.
- **The cluster's credentials**: `make primary-check` says until when they hold and warns 90 days
  before; `make cluster-upgrade` renews this tool's copy; an expired copy is named as the reason
  instead of "the cluster does not answer".
- A cluster formed again after `make cluster-destroy` gets each project's namespace again.
  `make primary-check` fails when Docker is missing or refuses this user. A failed image build is
  kept and the command to repeat it is printed whole. `project suggest` names only stages that can
  run, and `project audit` lists stage names that cannot.
- **`make image-prune-commits` works against the real registry again.** It asked for the list of
  repositories in one page of 10000, which the registry refuses with a 400; it now reads the list
  page by page.

## 0.2.8 — 2026-12-25 (contract 1)

- **A pass is said only when every shard passed.** `wait` on a run cut into shards looked at the jobs
  the cluster still had: with one killed for memory, stopped, or dropped after a day, the rest
  passing was told, and stored for later requests, as the pass of the whole run. The run's jobs are
  now written down when it is submitted, and a missing one counts as what the primary kept of it.
  Waiting for one shard stores no verdict; a shard submitted again at a larger size takes the
  killed one's place; a cluster that does not answer is waited for instead of read as a run gone.
- **A shard lost with its node is not a red one.** With `on_shard_failure = stop` it stopped the
  others, and the run could end as passed.
- **A run that never became a job no longer looks like a red test.** No node large enough, a refused
  submission: 96. No such stage: 95. A stage described wrongly: 91. All were 1, the code of a failed
  test. Shards accepted before one is refused are removed.
- **What a commit can reach on the primary.** A manifest could name a secret file outside the
  project's own (the fleet's key, the cluster's credentials), a link in `.primary-facilitator/` as
  the image's setup script, or another project's name; a run's id could hold a path; and
  `node_label` could put a privileged stage on a primary that takes none. All are refused. A
  client pushes only to its own ref. *A pipeline request from a client now always needs
  `client_pipeline_build = 1`, not only with a `pipeline_build`: its manifests are applied with the
  cluster's administrator rights.*
- **`project init` writes a manifest that runs as it is**: this project's name and address (without a
  user name or token in it), commits fetched from the primary, no example secret. `discover` says
  when the repository is still the template's.
- **Following a waiting run costs a third.** Each follower asked the cluster four times every three
  seconds, a quarter of a CPU; it now waits ten seconds at a time. A follower ends when its machine
  no longer has a cluster.
- A run that has ended keeps its end when it is cancelled afterwards; the collector of abandoned runs
  leaves a run alone once any of its shards has started; a verdict names the image its job ran in.

## 0.2.7 — 2026-12-24 (contract 1)

First usable shape, exercised on labs of a primary and two to four machines. The version (the
`VERSION` file) moves with the consumer kit's (`KIT_VERSION`); the kit's own history is in
`consumer/README.md`, Kit versions.

- **A session can stop the runs it started, and only those (kit 0.2.7).** `primary-facilitator stop
  RUN` takes a waiting run out of the queue or stops a running one; `--requeue [--size S]` submits
  it again and moves whoever follows it to the new run; `stop --mine` clears what a session left
  behind. A run now records the session, the branch and the priority it was started with, shown by
  `status` and `queue`; `stop` compares machine and session and refuses everything else, with no
  flag to override it. `cancel` stays the operator's. (Met: a run at a size only one node could
  take waited over 90 minutes while smaller runs took that node each time it freed, and the
  session that wanted it resubmitted could do nothing.) A stopped run ends with the new code 97,
  never as failed, and answers no later request. The contract stays 1: nothing that existed
  changes meaning. *Consuming projects: update the installation on each client, or its runs carry
  no session and cannot be stopped this way; `primary-facilitator project kit`; allow `stop` in a
  hook that refuses `cancel`.*
- **The queue's times are those of the machine.** The usual time of a stage was the median over all
  nodes and shards, so a run on a slower node was called past its usual time a quarter of an hour
  early and whatever waited behind it was promised a start that did not come. It is now that of the
  same shard on the same node (three recorded runs or more, else the closest record there is). Over
  a lab's recorded runs the mean error fell from 15 to 3 minutes for the longest stage.
- **`status` no longer asks the cluster once per run.** Size, image and machine came from a question
  for every row, so the table took over a minute at 260 runs; they now come with the one question
  that already named priority, branch and session.
- **A client that is behind is told so.** A run that arrives with neither session nor branch, as
  from an installation older than 0.2.7, says that `stop` will refuse it and what to update.
- **A replaced run leaves the queue sooner.** A waiting run nobody follows is stopped after
  `replaced_minutes` (10; 0: no sooner) instead of `abandoned_minutes` when the same machine has a
  live run of the same stage and branch for a newer commit that contains it. (Met: five commits of
  one branch in the queue at once, three of them followed by nobody.) A run that has started, or
  that somebody follows, is left alone as before.
- **A waiting run nobody follows any more is stopped by the primary.** `abandoned_minutes` (60; 0:
  never): only a run that was followed once, still waits, and whose last follower is gone.
- **A request made in the seconds after a `cancel` no longer joins the run that is ending.**
- **Sending a commit to the primary no longer runs the project's `pre-push` hook.** A client
  pushes its commit to the primary with `discover`, `capacity`, `run`, `stack` and `pipeline
  request`, and git ran the project's hook at each: in a project whose hook is its gate set,
  `discover` took over 60 s and loaded the machine the cluster was to relieve (met), and a red
  hook read as a primary that cannot be used. The hook still runs on the project's own pushes.
  *Consuming projects: nothing to change; update the installation on each client.*
- **The helper's `status` asks the installation once, and not when the answer is local (kit
  0.2.6).** Kit 0.2.5 looked up the shipped kit with a `discover` of its own, before the level
  was read: on a client each `status` waited seconds more, at level `off` too, where the helper
  promises never to ask (met: 0.06 s became 7 to 15 s, in a project whose verify scripts call it).
  The kit's version now comes with the one `discover` that decides; a shipped kit older than the
  copy is no longer announced. *Consuming projects: skip 0.2.5; `primary-facilitator project
  kit`, then the copied suite.*
- **A machine switched on again is put back into scheduling by itself.** After `node-poweroff` a
  machine stayed out until someone ran `node-resume` (met: a run waited 72 minutes for two that
  were on). `node-poweroff` and `node-reboot` now note which boot they ended; a machine that is
  Ready on another boot is put back when a run is submitted, once a minute while one waits, and
  when `discover` finds no node ready. One held back by hand is left alone. New setting
  `auto_resume` (default 1; 0: as before). *Consuming projects: nothing to change.*
- **A stage's size is chosen from the nodes its `node_label` allows.** Only the job knew of the
  label: the choice of a size, and `capacity`, counted the room of nodes the stage never runs on,
  so a run could take a size that waits while a smaller one had room. `capacity` now names such a
  node (`never_on`, why `label`), and a stage whose label no node carries is refused at once.
  `make project-capacity` no longer ends in a division by zero when the local profile only adds a
  `node_label` to a stage of the manifest.
  *Consuming projects: nothing to change; a program that reads `never_on` may meet the new word.*
- **The queue names machines held back, and they no longer count as free.** With both test nodes
  switched on again and not yet resumed, a run waited 72 minutes and `queue` said only that they
  hold `nothing the cluster reports`; it now names each node that could take the run and is out
  of scheduling or not ready, with `make node-resume` (`held_back` in `--json`), and a follower
  says so too. `capacity`, `test-queue` and the choice of a run's size counted such a node as
  free; it now has nothing free. A run its stage's `node_label` keeps off the primary was
  explained with `primary_privileged_jobs = 0` whatever the setting; it now names the label.
  *Consuming projects: nothing to change.*
- **`node-reboot` and `node-poweroff` drain the node first.** A run on a machine that went down
  under it ended as exit 255, a failure of the code, and the retry of a run lost with its node
  never fired (met on a real reboot); now the node is drained, the run is evicted and started
  once more, and passed.
- **Node capacity is read as JSON.** `node_capacity` (what sizes are chosen from) asks
  `scripts/queue.py --capacity`, which reads nodes and pods as JSON, instead of parsing the text
  of `kubectl describe nodes`; the size choice and the queue now read the cluster the same way.
- **A waiting run that can never start is marked and cancelled; the wait can be capped.**
  `make test-queue` (and `queue.py --json`, `impossible`) marks a run no node of the cluster can
  ever take, nodes out of scheduling counted as able; its follower cancels it with 93. New
  setting `max_queue_minutes` (default 0, no limit) cancels a run that waited longer.
- **`size_policy = throughput` counts only runs waiting for room.** A pending run counts when the
  scheduler left it for want of CPU, memory or run slots; one placed and pulling its image, or
  one no node's labels allow, no longer keeps every later run at its smallest size.
- **A run lost with its node is started once more.** A test job now has `backoffLimit: 1` with a
  `podFailurePolicy`: a pod evicted or lost with its node (`DisruptionTarget`) counts as the one
  retry, and any non-zero exit fails the job at once as before. The follower moves on to the
  new pod and keeps the log in the same file; before, a reboot or a drain ended the run as 93.
- **A run too big for every node is refused, not queued for ever.** A size more than any node
  the run may use offers even when idle stops `test-run` (and a stack) with the nodes and what
  they offer; before, the job was created and waited (met: 150 hours). A size that fits an idle
  node still waits for one.
- **The lab decides where a stage may not run.** `stage.<name>.node_label` in the primary's
  `config/local/projects/<name>.conf` now applies, and wins over the manifest's; before, a
  manifest left the local file only its quota and secret files (met: a node whose disk takes
  ~24 ms a synced write stalled a stage's databases in their setup, and only the project could
  keep the stage off it). A `node_label` on the role key no longer names that key twice in the
  job. *Consuming projects: nothing to change.*
- **An older run can be found again, and a run cancelled while it waited is recorded.**
  `status` lists the runs whose pods still exist, a day; after that only `benchmark`'s last 15
  runs named any, so an older run's id, and with it its kept log, was out of a client's reach
  (met: three runs of a stage on one node that never passed, to be read, and nothing to name them
  by). `benchmark --stage S --node N --last N` (and `make project-benchmark STAGE= NODE= LAST=`)
  narrows the last runs. A run cancelled before it started had its pod gone before its follower
  could read it, and was never recorded; `cancel` now reads what the record needs from the job
  before it deletes it, and the run is recorded as `cancelled`. *Consuming projects: nothing to
  change.*
- **A limit on the runs with their own Docker daemon a node takes at once.** CPUs and memory
  left room for three runs of a stage that builds images and starts databases on the primary,
  whose disk carried one; the disk and the cluster's datastore on it stalled for two hours
  (`docs/findings/a-primary-disk-under-builds.md`). `docker_runs_per_node` (0, no limit, the
  default) and `node.<name>.docker_runs` set it; each submission writes the number on each node
  that takes jobs as the resource `primary-facilitator/docker-runs`, and a job of a stage with
  `inner_docker = 1` (and a stack kept for a client) asks for one, on its Docker daemon. The
  scheduler holds the count; `queue` says when it is what a run waits on (`held_by`). *Operator:
  with a number for the primary, `primary_privileged_jobs = 1` can open it to such stages again.
  Consuming projects: nothing to change.*
- **A client's questions about runs are answered wherever its checkout has moved to.** `status`,
  `queue`, `logs`, `wait`, `cancel` and `benchmark` carry no commit to the primary, and the primary
  refused them unless it held the commit the client's checkout was at: after every new commit or
  pull, until the next `run` or `discover` (met: a run submitted from a client, its checkout
  pulled a moment later, and `cancel`, `wait` and `status` each answered `commit … has not
  reached the primary`, exit 94, so the client could not stop its own run). The primary now
  answers them, and `pipeline status`, with the project as the commit that client last sent
  describes it. `run`, `pipeline wait` and `pipeline cancel` are about a commit and still need
  it; a client that has sent nothing of a project is refused as before, and no longer with a
  traceback when no client ever sent it. *Consuming projects: nothing to change; the fix is on
  the primary, so it holds once the primary has it, whatever the client has.*

- **The documentation is brought to the state of the code**, after an audit of every runbook,
  design document, template and the kit's README against it. Among what was wrong: features
  described as not built that are (stacks from a client written, `cluster-leave` proven, a
  manifest in a real project, per-node caches, the stack priority class, `pipeline-plan
  ACCEPT=1`), settings described that nothing reads (`exclusive`, `BACKEND=`, `stack_max`,
  `stack.keep`, `PRIMARY_FACILITATOR_LANE`/`_ROLES`), exit codes (capacity's 94/95/96, doctor's
  94, audit's 1 for `MISS` only, 130 in runbook 4), the job environment (now complete in
  `docs/project-contract.md`), and `run_ttl_hours`, missing from the cluster template. Runbook 3
  gains stage F, keeping an integration current; a finding records how image builds starved the
  primary's disk (`docs/findings/a-primary-disk-under-builds.md`). The audit also found four
  faults, fixed: `wait` on a gone run recorded out of memory answered 137 instead of 93; on a
  gone run cut into shards it always answered 93; a record begun before the `containers` column
  kept a header one name short; the messages listing what a client may ask named fewer verbs
  than the primary serves.
- **A project is told when its copy of the kit is behind (kit 0.2.5).** A copy of the kit is
  the project's own; only `project audit` compared it with the installation's, and a project's
  agents may be denied that verb (met: a project a release behind, with nothing to tell it).
  `discover`, which every agent may call and a client asks its primary, now names the copy, its
  version and the one this installation ships (`kit` in `--json`; one line in the text when it
  is behind), read from the commit. The helper says it on `status` from 0.2.5. The kit's README
  has a table of kit versions and what each changed. `queue` reads every node-affinity
  operator. *Consuming projects: `primary-facilitator project kit`, then the copied suite.*
- **Mirrored images are put back after the cluster is formed again.** `cluster-destroy` removes
  the registry's data with k3s, and its DRY_RUN did not say so; a cluster formed again started
  with an empty registry, and a stage whose bases had been mirrored built them again in every
  run (met: 155 to 5654 seconds a run, for days). `image-mirror` now writes down what it mirrored
  (`config/local/state/mirrors/<project>`, kept by `primary-backup`), `make image-mirror AGAIN=1`
  puts every one back from this machine's copies and names any no longer there, and
  `cluster-destroy` says what it removes and what to run after. *Operator: after a re-form or
  a move of the primary, `make image-mirror AGAIN=1 PROJECT=…`.*
- **The queue in plain words, and what each run used.** A run that waited said only the
  scheduler's `0/3 nodes are available: 1 Insufficient cpu, 1 node(s) didn't match Pod's node
  affinity/selector, 2 Insufficient memory` (met: a run waited 87 minutes with no word of what
  for). `primary-facilitator queue` (capability `queue`; read only, served to clients) and `make
  test-queue` now say, for each run that waits, its place, the nodes it can never go to and why,
  what it waits behind and about how long, and the node and time it is expected at, from the
  usual time of each stage's recorded runs; a follower says the same on an `in the queue:`
  line. `status` gives a run that ended what it used beside what it reserved, and `status
  --json` the figures as `used`. The runner now also measures the time the stage's containers
  and itself were held back by CPU limits (`throttled_seconds`, from the job's Docker daemon),
  kept in the record's new last column `throttled_s`; a record from before gains the column.
  *Operator: nothing to do; the next run builds the new runner image by itself, as it does
  whenever the runner changes (verdicts of the old runner are then not reused). Consuming projects: nothing to change; a project that
  sizes its stages may read `used` instead of asking for the figures.*
- **A run the cluster no longer has is answered, never "no run here".** `wait` on a run whose
  job was gone (removed a day after it ended, or cancelled while it waited) said `no run <id>
  here` and failed, which a client read as a red check on a change that was fine (met: two runs
  cancelled while they waited, before a cancel was marked). It now answers from what the primary
  kept: the cancel mark (130), the run's record (its own code), the last line of its kept log;
  with none of these, 93, no verdict, with the reason. The container report of a red stage also
  says that `exit=137` without `oom_killed` is most often the stage's own teardown, not the
  cause (met: Postgres containers taken for the cause when the stage had given up on them).
  *Consuming projects: nothing to change.*
- **A cancelled run is cancelled, not failed.** `cancel` deleted the job and left nothing behind,
  so whoever followed the run saw what the deletion did to it: a runner killed at the end of its
  grace period (exit 137), or a job gone (exit 93), and the record counted the killed one among
  the stage's failures (met: a client cancelled the three stages of a commit it no longer needed,
  and gates was recorded as `exit-137`). `cancel` now marks each job of the run first, with who
  asked and when (`config/local/state/cancelled/<project>/`, kept a week); a follower that finds
  the mark says `cancelled by <who> at <when>` and `CANCELLED`, and ends with 130, the code a
  pipeline's cancel already gave. `run --json` says `"verdict": "cancelled"`. The record keeps
  the run as `cancelled`, lists it among the last runs and leaves it out of the stage's figures.
  A job deleted any other way still ends as before. *Consuming projects: nothing to change; the
  helper passes 130 through and does not run the stage locally for it.*

- **`capacity` names the nodes a stage can never use.** A node stood idle while runs of one
  stage waited for over an hour, and nothing said why (met: a stage whose smallest size was
  10 GiB, three runs of it waiting, and a node offering 6.2 GiB with nothing on it). `capacity`
  and `make project-capacity` now print one line per stage and node that no run of the stage can
  ever go to, with the cause: its smallest size is more than the node offers, or the node is the
  primary and the stage starts containers (`primary_privileged_jobs = 0`). `capacity --json`
  carries it as `never_on` per stage, and `project audit` warns of the first cause, which the
  project's sizes decide. Two things `capacity` said wrongly once the primary takes jobs are
  corrected: it counted the primary's room for a stage the primary is closed to, and it printed
  the primary as "for local work, not for runs" (asked from a client it also called the primary
  "this machine"). *Consuming projects: nothing to change; a node named there is used once the
  stage has a size that fits it, or is cut into shards.*
- **`run --detach` from a client returns.** The shell that started the primary's own follower
  of a run kept the command's output open until the run ended, so a client's connection stayed
  open after "submitted" (met: a detached run from a client that never returned). The follower
  and the shell that starts it now hold none of it. *Consuming projects: nothing to change.*
- **The marks of runs that ended are removed.** A run's mark in `state/going/` (what lets a
  second request follow it) stayed after the run (met: 290 on an idle cluster). Each submission
  now removes the marks none of whose jobs is still going, with one question to the cluster and
  only when it answers; a mark less than a minute old is left. `discover` is now tested whole
  on a cluster with the primary in each of its shapes. *Consuming projects: nothing to change.*
- **`discover` no longer calls a working cluster unusable once the primary takes jobs.** It
  counted the primary among the nodes this machine needs a route to on the cluster's network,
  and the primary has none to itself (met: after `primary_schedulable = 1`, 3 nodes ready against
  2 routes, "lost its routes" from `discover`, and a project's stages ran locally all night). The
  primary is no longer counted; `make cluster-status` already left it out. *Consuming projects:
  nothing to change.*
- **A run is followed through a break in the cluster's answers.** A follower read any failed
  question to the cluster as the pod gone (met: `make cluster-init` restarted k3s on the primary
  for under a minute, and two runs that went on to pass were ended by their followers with
  `pod gone`, exit 93, and never recorded). Now only the cluster's own "not found" ends a run as
  gone; while it does not answer the run is waited for, up to half an hour, and a stage still
  running when it answers again has its log followed on from where it stopped. *Consuming
  projects: nothing to change. Operators: such a run can be taken up with `make test-wait`.*
- **A run followed from two places is recorded once again.** Followers took turns by making a
  directory, and the `mkdir` of uutils, the default on Ubuntu 26.04, told two at once that each
  had made it (met: six runs in one project's record twice, at the same second; 47 of 100
  concurrent attempts both succeeded, against none for the system call). They now take turns
  with `flock`, which a killed follower lets go of by exiting; without `flock` the directory is
  still used. *Consuming projects: nothing to change. Operators: rows already doubled stay
  until removed by hand (see runbook 06).*
- **The primary can take test jobs, after the test nodes: `primary_schedulable = 1`.** The
  setting existed but only dropped the taint from the configuration: jobs were still held to
  `role=test`, sizes were chosen from the test nodes alone, and k3s kept the taint the node was
  made with. Now a job may run on the test nodes or the primary, preferring the test nodes; the
  primary's room counts for sizes; `make cluster-init` keeps a reserve for the cluster there
  (`primary_reserve_cpus = 2`, `primary_reserve_memory = 4Gi`), maps the registry name as on a
  node, and puts the taint on or takes it off the live node. Pipelines stay on their nodes. A
  stage that starts containers stays off the primary unless `primary_privileged_jobs = 1`: its
  daemon is privileged, and the primary holds every credential. A primary still tainted is not
  counted as ready or as capacity. *Consuming projects: nothing to change. Operators: applying
  it restarts k3s on the primary.*
- **The record of a run keeps what its whole pod reserved, Docker daemon included.** The daemon
  of a stage that starts containers is a sidecar, which the cluster lists among the init
  containers; the record read the containers alone, so such a run showed the runner's share
  (met: 0.8 CPU and 2 GiB for a pod that reserved 4 CPU and 10 GiB). Sizes for such a stage are
  now suggested from its runs measured with their containers, beside older records that are
  left out and counted under `Read with care`; a stage is known to start containers from any of
  its runs too, so one brought by a client's manifest is no longer read as its runner alone
  (it was told "1024 MB would hold it" for a suite that peaks near 5 GB). *Consuming projects:
  nothing to change.*
- **A stage can be marked the cluster or nothing: `stage.<name>.offload = only`.** It goes to
  the cluster at every level but `off` and is never run on the machine that asks: not when the
  cluster cannot be used, not after the cluster fails, not with uncommitted changes (exit 94).
  At level `off` it is not run, unless `--offload off` is on the call. A machine with no
  primary-facilitator installed runs it locally as before, so the mark does not break a
  contributor without a cluster. `status <stage>` prints
  `not run (…)` for it. Asked for by a project, to keep its browser end-to-end suite off a small
  operator machine when the cluster is off. *Consuming projects: refresh the kit
  (`primary-facilitator project kit`, helper 0.2.4) to use the mark; an older helper refuses
  it as an unknown word (exit 95). Add the new line of `agent-instructions.md`.*
- **`make cluster-usage` says when a hot machine has no fan to read.** The FAN column read only
  the controller `node-fan` drives, so another machine's fan was `-` even when its sensor chip
  reports one, and a machine at 92 C with no fan reading looked no different from one whose fan
  was simply not read. It now falls back to any sensor chip's fan and notes `no-fan-reading` on a
  hot machine that has none. *Consuming projects: nothing to change.*
- **A client's runs are counted as runs.** `make client-list` and a client's limit
  (`client-limit`, `client_max_runs`) counted the client's active jobs: one run cut into four
  shards was up to four runs, and a stack the client kept was one more for as long as it was
  kept. A run is now one job or the shards of one, and a stack is not a run. *Consuming
  projects: nothing to change; a client near its limit may now be let in where it was refused.*
- **A run that does not reuse a pass says why.** The record showed the same stage of the same
  commit passing two and three times after verdict reuse existed, with nothing to tell a new
  runner image from `--fresh` or a lost log. A run started although a pass is kept now says so
  first, with the reason; a verdict keeps the runner image it was reached with. *Consuming
  projects: nothing to change.*
- **The primary keeps every run it submits.** A run asked for from a client was followed only
  inside that client's SSH session: when the connection dropped, a run that passed left no
  verdict, and its shards' logs went with the pods a day later. The primary now starts a
  detached follower of its own for each run, which saves the logs and records the verdict
  whatever happens to the caller. *Consuming projects: nothing to change; `setsid` (util-linux)
  is needed on the primary, as it already was for pipelines.*
- **Two requests taking over an abandoned pipeline at once no longer both take it.** Each found
  the claim abandoned, removed it and made its own, and one could remove the claim the other had
  just made: the loser ended with `mv: cannot stat …/info.new` instead of naming who holds the
  pipeline (seen as a test that failed one run in two or three). Taking the claim is now one
  request at a time on the primary (`flock`, util-linux). *Consuming projects: nothing to change.*
- **A stage's own containers are held to its job's limits.** With `inner_docker = 1` the
  containers a stage started ran outside its pod's cgroup, so a node reserved below its size
  could run far above it, unseen by Kubernetes. The job's Docker daemon now starts them under the
  pod, and one container over the memory share is killed alone, not the whole stack
  (`docs/findings/inner-docker-limits.md`). *Consuming projects: a stack whose containers took
  more memory than `PRIMARY_FACILITATOR_DOCKER_MEMORY_MB` is now killed for memory; make their
  limits add up to the share, or give the stage a larger size.*
- **`make cluster-upgrade`** moves k3s to a newer version (`K3S_VERSION=`, else `k3s_version`,
  else the channel's current one): the server on the primary first, then each test node drained,
  upgraded and checked Ready before the next. Refuses a downgrade, a skipped minor version, and
  running runs or kept stacks unless `FORCE=1`. *Consuming projects: nothing to change.*
- **A stack from a client**: `primary-facilitator stack up | status | logs | exec | open | down`
  work on an operator machine, through the primary, for the client's own stack. `stack open`
  puts every port of `stack.ports` on the client's localhost over the client's existing,
  restricted key (each connection travels as `stack connect`; no port forwarding is allowed to
  the key), and keeps the stack from counting as idle while it is open. *Consuming projects:
  declare `stack.*` in the manifest (docs/stacks-for-clients.md); the primary needs this version.*
- **Publishing a commit to the project's sources is serialised**: runs that start together (the
  legs of a pipeline, two clients) used to collide on git's ref locks and all but one failed with
  `could not put commit … failed to push some refs`. One lock per project now covers the
  publish, and the message gives git's cause, not its closing line. *Consuming projects: nothing to
  change; run `primary-facilitator project audit` to confirm.*
- **A client's push takes the same lock**, and so does the tree checked out for its request: the
  lock above covered only the primary's own publish, so a client's commit arriving while a run on
  the primary published could still be refused. **`doctor` on the primary says whether each
  project's sources take a push** and names a lock file left by a killed push, with the command
  that clears it. *Consuming projects: nothing to change.*
- **A secret file for named stages only**: `secret_file.<id>.stages = <stage> …` (`stack` for a
  kept stack). A job of another stage is not told of the file and does not mount it; without the
  key every stage gets it, as before. `make project-check` says which stages get each file.
  *Consuming projects: nothing to change; add the key where a file belongs to one stage.*
- **`status --json` says what a pending run waits on**: `waiting` (`cpu`, `memory`, `cpu,memory`,
  `other`, null) and `waiting_on`. Additive; the contract stays 1 and the kit is unchanged, so
  `project kit` has nothing to copy.
- **Per-commit images kept in bounds**: `make image-prune-commits` removes a project's
  `<image>:<commit>` tags in the cluster registry once the commit is older than
  `image_commit_days` (7), never a named tag or an image a newer commit shares; `GC=1` frees the
  space.
- **Several stages from one verify command**: the helper's `run-all <stage> '<local command>' …`
  runs each stage as `run` would, side by side, with one verdict line per stage and
  the first failing stage's code. Runbook 3 has a stage for a stack and one for a browser.
- **A project's stack kept on the cluster**: `primary-facilitator stack up | status | logs | exec |
  open | down`, one per project and machine, below every test run, removed when unused for
  `stack.idle_hours`. On the primary; run on a lab.
- **Downloads inside a stage's own Docker daemon no longer stall**: the daemon and every network
  it makes use the pod's packet size. Measured on a lab: GitHub downloads in a build that timed
  out three times of three took 0.2 s each.
- **A stage's verdict survives its cleanup**: files a container wrote into the checkout as
  another user no longer turn a passed stage into exit 1.
- **A sharded run that stops at its first red shard**: `stage.<name>.on_shard_failure = stop`;
  the shards still going are stopped and the verdict is given at once. Run on a lab.
- **Where a stage runs, set and shown by one command**: `primary-facilitator policy` says which
  offload level holds for a project on this machine and from where (a call, the session, this
  machine, the manifest, the default); `policy set offload LEVEL|default` gives one machine its
  own level, read by the helper. `project audit` names a level set for the machine or carried in
  a session's environment.
- **One verdict per stage and commit**: a stage that passed for a commit is answered from that
  run and takes no node (`--fresh`, `verdict_reuse = off`). Run on a lab. A request while the same
  stage of the commit is still running follows that run instead of starting another.
- **Stages that start containers**: `stage.<name>.timeout_minutes`; the job is told what its own
  Docker daemon has (`PRIMARY_FACILITATOR_DOCKER_CPUS`, `PRIMARY_FACILITATOR_DOCKER_MEMORY_MB`).
- **Measurements**: `benchmark` names a size that reserves far more than its runs used.
- **This repository's procedures as workflow graphs** (`okf/workflows.jsonld`, `make dev-workflow`):
  the graph gate refuses a loop that does not say what stops it.
- **Cluster**: `primary-*`, `node-*` and `cluster-*` commands take a list of machines from
  password SSH to a k3s cluster with an image registry and priority classes. Power off, reboot
  and resume of the nodes. Removing the whole cluster is written and not yet run for real.
- **Usage**: `make cluster-usage` shows per machine what jobs reserved next to real load, memory,
  swap, temperature and fan speed. `node-forget` also removes what was recorded about the machine.
- **Jobs, from a first consumer's runs**: `status --json`; the image a run used is in its log and in
  `status`; the job's git identity is configuration, not exported variables, so a fixture's own wins;
  a refused first fetch is logged with its reason; the job's identity and locale are in the contract.
- **Operator machines**: `client-*` let another machine (macOS included) use the cluster through the
  primary over one restricted SSH key, its commit travelling with the request; `session-*` keep an
  agent running in tmux; `primary-restore` moves the configuration to a new primary. `status` says
  which machine started a run. A client may be given a limit on its runs at once (`client-limit`,
  `client_max_runs`); `run --changed` works from a client, the listing running where the tree is;
  `run --stages A,B`; `client-remove` stops keeping what the client sent; a cluster command on a
  client says it belongs on the primary. Tested over a real SSH connection to a disposable host
  (`tests/client-ssh.sh`); clients have since run between two machines of a lab.
- **Secrets for a pipeline's stack**: a run creates `primary-facilitator-env` (from `pipeline.env`) and
  `primary-facilitator-files` (from `pipeline_secret_file.<id>.source`) in the pipeline's namespace before
  the stack and removes them with it; names in plans and logs, contents never. Tested as a plan.
- **Clients**: the connection to the primary is given no input of the caller's, so a command run in a
  background job is not stopped by a key pressed in the terminal, and does not eat a script's input.
- **Offload levels**: the helper a project copies sends work to the cluster by a level,
  `off`, `landing`, `heavy`, `busy`, `all` or `only`, set in the manifest (`offload`, and per stage
  `stage.<name>.offload = never | heavy | always`), for a session (`PRIMARY_FACILITATOR_OFFLOAD`) or
  on one call (`--offload`), which overrules the rest. `PRIMARY_FACILITATOR_MODE` keeps working.
- **Projects**: a `key = value` profile, a check against the project contract, a namespace with a
  quota on requests, secret files loaded by name, a read-only source service for unpushed commits.
- **Runs**: a runner image built from the profile; one stage of one commit as one job, with a
  private Docker daemon when the stage needs one; sizes chosen from free capacity; infrastructure
  failures reported apart from test verdicts; logs kept on the primary.
- **Integration**: the `primary-facilitator` command (discover, capacity, run, status, logs, cancel, doctor,
  project init), a manifest in the project, and a consumer kit a project copies, which falls back
  to a local run when no facilitator is usable.
- **Repository**: a knowledge graph in `okf/` with a gate, end-to-end tests against throwaway
  hosts and repositories, a website under `site/`. Verified locally with `make dev-verify`;
  no pipeline runs on the code host.

- **Image cache and a moved primary**: `image_cache_port` runs an optional cache of the public
  image registry on the primary for jobs and nodes. When the primary
  loses the address the cluster was formed on, every command says so and names the address.

- **Pipelines**: for a test stack larger than one machine, `pipeline-plan` divides the project's
  declared services among unequal nodes in a dialog with the operator, `pipeline-apply` creates
  the standing part with Terraform, and `pipeline-run` takes one commit through: its images,
  its stack on those nodes, the test stages against it, one verdict, the stack removed. A stage
  can be cut into shards (`stage.<name>.shards`). Run on a lab with a demonstration stack.
- **A pipeline is claimed while it is used**: the claim is taken in one step and says who asked,
  for which commit, since when and at which step. A run belongs to the primary and outlives the
  terminal that asked for it; it has a time limit (`pipeline_run_minutes`), a kept log and a
  recorded verdict. `pipeline-status`, `pipeline-wait`, `pipeline-logs`, `pipeline-cancel`,
  `pipeline-release`. A kept stack keeps the pipeline; a run first removes what an earlier one left.
- **A queue per project**: `pipeline-request` names a commit, not a pipeline. It waits its turn,
  takes the first free pipeline of the project and joins a run or a request of the same commit;
  `pipeline-status` lists what waits, `pipeline-cancel REQUEST=…` takes a request out.
- **A record of measurements per project**, as text on the primary: every finished run adds what
  it reserved, where it ran, how long it waited and ran, and the CPU time and peak memory it
  really used. `primary-facilitator benchmark` (capability `benchmark`) and
  `make project-benchmark` print the summary.
- `stage.<name>.prefers = cpu | disk`: a job leans to the node measured fastest at that.
- Several runs asked for at once (stages side by side from one make) prepare the project one
  at a time: the image is built and pushed once, the others wait and find nothing left to do.
- **A pipeline's nodes belong to its run**: a run checks that its nodes are ready and marked,
  closes them to other work with a taint for its length, and its test jobs run on them only.
  Capacity answers show the nodes of a pipeline in use as having nothing free.
- **Pipeline runs through the command**: `primary-facilitator pipeline request | status | wait |
  cancel`, from a project's directory, on the primary or from a client (capability
  `pipeline-request`). A client sees its project only and stops only what it asked for; its
  commit may name a build command that runs on the primary only with `client_pipeline_build = 1`.

- **Measured machines**: `node-benchmark` records each machine's speed per core, with all cores,
  memory throughput, disk and network, using sysbench, fio and iperf3 already installed there.
  `pipeline-plan` proposes a service that says `prefers = cpu | disk` for the fastest fitting node.

- **Prepared, surveyed and cooled machines**: `node-prepare` (tools and one start-up unit for the
  fan driver and the processor governor), `node-survey` (what each machine is, kept on the
  primary), `node-fan` (raise or restore the lowest fan speed on hardware that allows it;
  automatic around runs with `fan_auto = 1`).

- **Since the first cluster**: `node-wake` (wake-on-LAN, with the hardware address recorded by
  `node-check`); `cluster-leave FORCE=1` for a machine that no longer answers; `fetch_refs`
  brings other branches into a job as `origin/<branch>`; a job has a neutral git identity;
  stages that do not need each other run side by side; `cluster-status` reports each machine
  that is not simply working and the command that fixes it; `primary-backup` and `node-reserve`.

- **From the first project's review of the consumer kit**: exit codes 90 to 99 are reserved and
  the command's own moved there (94 not usable, was 3; 95 used wrongly; 96 could not prepare);
  `--field` prints single values so nothing parses JSON; `wait` follows a run submitted earlier;
  the helper runs locally when the tree has uncommitted changes (the cluster tests a commit),
  names the run id first and says the run continues when it is stopped, has a `version`
  subcommand and ships with its own suite; a job's clone is removed when its stage ends;
  `fetch_refs` takes a pattern. Fixed: with `fetch_refs` set, a job checked out the last branch
  fetched instead of its own commit.
- **For a project's own stack**: `image-mirror` puts an image in the cluster registry and a
  job's Docker daemon pulls it through `PRIMARY_FACILITATOR_REGISTRY`; `run --changed` runs only
  the stages the project's `changed_stages` command names for a commit.
- **With the lab off**: `--on-primary` runs a stage on the primary itself; a stage killed for
  memory is retried once at its next size up; `wait`, `logs`, `status` and `cancel` no longer
  need a test node to be ready.

**Naming, before anything is released**: every identifier now carries the full name —
the command `primary-facilitator` (`pf` remains as a typing alias), `.primary-facilitator/`,
`PRIMARY_FACILITATOR_*` (was `FACILITATOR_*` and `PF_*`), `PRIMARY_FACILITATOR_MODE` with
`auto | local | cluster` (was `VERIFY_EXECUTOR` with `auto | local | facilitator`), namespaces
`primary-facilitator-<project>`, priority classes `primary-facilitator-land|fix|new`, the
registry name `registry.primary-facilitator.internal`, and graph identifiers under
`https://primaryfacilitator.com/kg/`. The contract number stays 1: nothing was released under
the old names.

Learned from real runs and fixed: the stage container could not signal its children under the
runtime's AppArmor profile; a nearly full disk on the primary took the registry down and k3s kept
it down until far more space was free; a repeated `cluster-init` did not restart k3s, so a new
setting was never applied; a network policy refuses a pod in its first seconds, so a job's fetch
is retried; `primary-facilitator` did not notice a changed runner image.

Known gaps: a stack of a project's own images through a pipeline; storage limits on jobs; a
password on the registry; an automated test that forms a real cluster; removing the whole
cluster has never been run for real.
