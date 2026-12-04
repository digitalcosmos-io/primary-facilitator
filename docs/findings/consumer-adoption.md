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

## Open

- First real run of a containerised suite as a stage: time against the local stack, memory
  peak against node size (no swap is the goal).
- Whether projects need a way to mark a stage "must not fall back" while others may.
