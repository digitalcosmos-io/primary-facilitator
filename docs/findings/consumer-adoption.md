# Finding: how a consuming project adopts the facilitator, and where the kit makes that hard

**Status: observed while one real project moved its verification to the cluster (2026-12-03),
watched from the operator's side; a running record, added to as the adoption goes on.** Nothing
here was measured with a timer unless it says so. Each item ends with the improvement it points
to; the improvements are not built.

## Observed

1. **A stale copy of the helper ignores the newer settings without a word.** The project carried
   a helper from before offload levels. `PRIMARY_FACILITATOR_OFFLOAD=only` set for every agent
   session had no effect; only the earlier `PRIMARY_FACILITATOR_MODE` was read. `status` still
   printed `cluster`, which looked like confirmation and was only the default.
   → *Improvement:* the helper prints its kit version in `status`, and warns when a
   `PRIMARY_FACILITATOR_*` variable it does not know is set. The CLI could compare a project's
   copy with the current kit (`primary-facilitator kit-check`).

2. **One wrapped entry point is not adoption.** Only one make target went through the helper,
   and none of the project's agent commands called it; the gates agents ran every day, and every
   suite that starts containers, stayed local. Setting the offload level changed nothing that
   mattered.
   → *Improvement:* runbook 03 adds a step "list every command your agent workflow runs to
   verify, and which of them start containers"; the consumer README says that a stage nobody
   calls is not offloaded.

3. **Where the level lives was unclear.** The operator set the level per machine in agent
   settings; the project later decided the default belongs in the manifest (`offload = all`) and
   that its machine setup must remove any forced level from settings.
   → *Improvement:* the consumer README states the order of preference plainly: manifest for the
   project's default, environment only for a deliberate one-off override, and a forced level in
   a settings file is a smell.

4. **The intent "cluster when available, else the old local stack" is level `all`, not `only`.**
   The first reading of "use only the cluster" chose `only`, which removes the fallback the
   operator wanted kept. The names read as the opposite of the intent.
   → *Improvement:* in the kit's docs, describe `all` as "cluster first, local fallback" and
   `only` as "cluster or fail", in those words, at the top.

5. **An uncommitted tree always runs locally.** Agent workflows that verify before they commit
   never reach the cluster.
   → *Improvement:* say "commit, then verify" in the consumer instructions; consider a
   throwaway snapshot commit sent with `pipeline_source = primary`, so a dirty tree can run too.

6. **Suites that start containers are the reason to have the cluster, and the least proven
   path.** A stage with `inner_docker = 1` and a stack built from a project's own images, with
   the stack's secrets, has not yet run for a real project (`pipelines-across-nodes.md` → Open).
   → *Improvement:* a worked example in `consumer/` of one such stage, with its local fallback
   being the project's existing Compose command.

7. **The project wrote its own split of one verify into a cluster leg and a local leg.** Some
   gates need refs or a signed-in code-host client that a job's fresh clone lacks, so the
   project runs the clone-judgeable set as a stage and the rest locally beside it, in its own
   script that waits for both and prints one verdict.
   → *Improvement:* the helper runs a local companion command alongside a cluster stage and
   reports one verdict (`run <stage> --beside '<local cmd>' -- <fallback>`), so each project
   does not write this again.

8. **The project wrote its own machine setup for connecting to the primary** and for clearing
   a forced level from agent settings.
   → *Improvement:* the kit ships that step (connect a client machine to a primary, check it,
   report a stray forced level) for a project's setup target to call.

9. **A primary that was switched off reached the client as a version mismatch.** `discover`
   exited 94 with its reason on stderr and nothing on stdout; the helper read an empty contract
   and said "speaks contract ?, this helper speaks 1". The project's agent asked the operator's
   side to investigate a mismatch that did not exist. *Fixed:* the helper gives discover's own
   reason when there is no answer. Still open: that reason says "cannot be reached or refused
   this client", two causes in one line, and nothing on a client can wake the primary.
   → *Improvement:* `discover` tells no answer on the network from a refused key; the primary's
   wake-on-LAN address is recorded at `primary-init` so a client can offer to wake it.

10. **The cluster is not yet faster per run; it is a different machine doing the same work.**
    Measured (2026-12-04): the project's clone-judgeable gate set as one stage took 606 s on one
    node at 6 CPU / 5 GiB, against 573 s with everything local; 16 earlier runs took 590–622 s,
    almost all on the same node while three others stood idle. The job used 3837 CPU-s (about
    6.3 cores on average) and 946 MB at its peak. It is bound by CPU, and its memory request is
    five times what it used.
    → *Improvement:* a stage can be split into shards that run on several nodes at once and are
    judged as one verdict (the project already has independent gate groups); sizes are proposed
    from a run's measured CPU and memory (`status` could print "used 6.3 of 6 CPU, 0.9 of 5 GiB").
    What the cluster gives today: it takes the load off the operator's machine, and runs of
    several sessions go side by side. *Built since:* a stage's shards prefer different nodes and
    the run keeps one id (runbook 3, B5); the project still has to cut its gate set.

11. **Right after the primary came back, a job's first fetch was refused** by the in-cluster git
    source service (`Connection refused`); its second attempt worked. `discover` already said
    usable.
    → *Improvement:* `discover` counts the source service as part of "usable", or says "starting".

12. **A suite red on macOS and green in the job** (on the trunk too). The job's Linux image is
    the reference the project's gates are judged on.
    → *Improvement:* the consumer README says so: when a local run and a cluster run disagree,
    the cluster's answer is the one that counts, and the local difference is the project's to fix.

13. **Wall-clock time read on a busy machine misleads.** A local fallback looked 160 s slower
    than a plain local run; the difference was waiting for the project's test lock and other
    load, not the facilitator (an unreachable primary costs one `discover`, about 8 s).
    → *Improvement:* the helper prints how long it waited before the command started, apart
    from how long the command ran.

14. **The operator's machine swapped while the cluster stood mostly idle.** Measured
    (2026-12-04, a 16 GiB machine): swap 3.15 of 4 GiB; the container VM was allowed all of the
    machine's memory; the project's development stack held about 11 GiB (two front-end dev
    servers 5.2 and 2.2 GiB, a test container at its 2 GiB limit, five databases); three test
    runs at once, among them a browser end-to-end build. Every one of them was a verification
    target that starts containers without the helper; the cluster had 28 CPU and 53 GiB free.
    → *Improvement:* `project audit` (built) names such targets; the runbook adds "cap the
    container VM's memory" for an operator machine. The helper's `busy` level could also read
    memory pressure and swap, not only load, so a local fallback is not taken on a machine that
    is already swapping.

15. **A project's first audit is long, and the order matters.** 38 verification targets
    started containers locally: browser end-to-end runs (about 20), worker suites, the API
    suite's parallel set-up, a smoke test of a site stack. The operator's priority was the
    browser end-to-end tests, the heaviest and the least proven on a cluster: they need a
    browser in the runner image, a stack inside the job's own daemon, images in the cluster
    registry, and shards.
    → *Improvement:* a worked example in `consumer/` of a browser end-to-end stage (image
    setup, a test composition, images mirrored, shards by spec), since every web project will
    meet the same four needs. `audit` could group its rows by directory, so a project sees
    "apps/ui: 13 targets" rather than thirteen lines.

16. **Two agent sessions, on two machines, took the same item from one brief.** One claimed it
    nine minutes before the other; both produced work and both sent runs to the cluster
    (`status` showed runs of two commits of the same stage, from two clients).
    → *Improvement:* nothing for the facilitator to decide (the project owns its backlog), but
    `status` already shows which client started a run; the agent instructions could tell a
    session to look at it before starting work the cluster is already doing for someone else.

## Open

- First real run of a containerised suite as a stage: time against the local stack, memory
  peak against node size (no swap is the goal).
- A stage marked "must not fall back" now exists (`stage.<name>.offload = only`, kit 0.2.4),
  asked for by the browser end-to-end stage to protect a small operator machine when the
  cluster is off. Not yet used by a project: whether an agent session, told exit 94 for it,
  reports it rather than running the suite by hand is still to see.
