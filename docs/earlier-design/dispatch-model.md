# The dispatch model

How the control node delegates backlog work. The design follows a pattern that mature
agentic projects already use **inside one machine**, and lifts it one level up.

## The single-machine pattern

A project that runs several agents in one session typically has an orchestrator shaped like this:

```
repeat for a bounded number of rounds:
  SURVEY   one reader lists every stage of the backlog, what is held, and N×k candidates
           in pick order (nearest-to-done first, then priority, then age)
  PICK     code, not a prompt, chooses up to N candidates that may run side by side:
           a new claim is taken only if the parts of the tree it declares are free
  CARRY    one agent per item, each in its own worktree, each taking the item as far as
           the rules allow; a failed verification gets a bounded number of fix rounds
  LAND     items that became ready are handed, serially, to the one routine allowed to merge
stop early on a round that moved nothing, and say per stage why
```

Properties worth copying:

- **The pick is deterministic and fails closed.** If the map of what is held cannot be read, no
  new claim is taken; work already in flight still continues.
- **Nothing waits silently.** An item that could not be taken is reported with what it waits on
  and who holds that.
- **"Nothing to do" and "nothing in my scope" are different answers.** An idle result lists
  every stage it looked at and why it yielded nothing; it is never reported as success.
- **Every agent has a deadline.** One that does not answer is reported as possibly still
  running and possibly holding a claim — never assumed finished, never assumed dead.
- **Merging is serial and delegated** to a single routine, because every merge moves the trunk.
- **The concurrency cap is the machine**, not the orchestrator: parallel verification runs are
  what exhaust memory, and a host-wide lock serialises them anyway.
- **Each item declares the model and effort it should be worked at**, and the dispatcher forwards
  them rather than guessing.

## The same pattern across a fleet

| Single machine | Fleet |
|---|---|
| session orchestrator | dispatcher on the control node |
| slot (one sub-agent) | node (one session running the project's own orchestrator) |
| cap N = slots | per-node cap = what that machine's memory and test lock allow |
| survey once per round | survey once per round **for the whole fleet** |
| pick by what is free | pick by what is free **and** which node can verify it (lane, capability) and has a free slot |
| carry prompt for one item | directed-work prompt for a node, naming its items |
| structured result per item | structured result per node, same verdict vocabulary |
| land via the one merger | land on the one node holding the `merger` role |
| deadline per agent | deadline per assignment; stale-claim report per node |

```
control node                               nodes
  survey (one session, one read of the backlog)
  pick   (code: free? capable node? free slot?)
  assign ───────── "work exactly these items" ──────▶  project orchestrator, limited to
                                                         those items, never merging
  collect ◀──────── structured result ──────────────────
  land   ───────── "merge what is ready" ───────────▶  the merger node only
```

### Why central pick instead of every node picking for itself

Letting each node run the project's full loop on its own works, and is how the manual setup
runs today. It has three costs that grow with the fleet:

1. **API quota.** A survey is many code-host calls (the queue, the open pull requests, the held
   map, per-candidate metadata). N nodes surveying independently spend N times the quota for the
   same answer. One survey per round, shared, removes that.
2. **Races between picks.** Claiming one item is atomic enough; "these two different items
   touch the same part of the tree" is not. Two nodes that read the held map at the same moment
   can both start conflicting work. A single pick resolves that within the fleet.
3. **No capability matching.** A node's own loop takes what is next, not what it can verify.

The independent loop stays available as a **degraded mode**: if the control node is offline, a
node can still be told to work its lane on its own.

## What a node is asked to do

One assignment = one invocation of the project's own orchestrator on that node, restricted to an
explicit list of items, with merging switched off. The node's session does the surveying,
claiming, worktrees, verification and pull requests for those items with the project's tooling,
exactly as it would for a human operator.

The dispatcher supplies, per assignment:

- the item ids;
- the cap on items in flight (from the inventory);
- anything the project's orchestrator cannot know itself (e.g. today's date, the checkout path).

It expects back, per assignment, a result it can read without parsing prose:

| Field | Meaning |
|---|---|
| `verdict` | `moved` · `partial` · `nothing-could-move` · `nothing-ran` |
| `advanced[]` | item, stage reached, pull request |
| `ready[]` | items waiting for the merger |
| `stopped[]` | items put down deliberately, with the reason |
| `blocked[]` | items that need a person, or whose state is unknown |
| `waiting[]` | items not started, and what each waits on |
| `timed_out[]` | agents that did not answer and may still be running |

`nothing-could-move` and `nothing-ran` are never treated as success: the first is information
about the queue, the second is a broken node. Neither is believed unchecked: if an assigned item
is still unclaimed and still free afterwards, the assignment did not run and is retried once.

## Fleet-level resources

Things no single node can manage, and the dispatcher therefore must.

### Accounts

Every node is signed in to each provider with **some** account, and the mapping is arbitrary:
all nodes may share one agent subscription, each may have its own, or anything in between. The
same holds for the code host. Limits belong to the account, not the node, so the inventory
names accounts and says which node uses which, and the dispatcher budgets per account:

- **Agent-provider usage limits.** An agent that hits its limit does not fail, it stalls. When
  several assignments on nodes sharing one account time out together, treat it as that
  account's limit: stop assigning to **those** nodes until the limit resets, and keep the nodes
  on other accounts working. Spread heavy items (high model, high effort) across accounts
  rather than stacking them on one.
- **Code-host API quota.** Shared by every node using the same code-host account. The survey is
  the expensive read, which is one more reason to do it once, centrally.

The dispatcher never handles the credentials themselves: an account is a label for grouping
nodes and tracking a budget. Which account a node is really signed in to is checked on the node
(the node check reports an opaque account id), so a mislabelled inventory is caught.

### Queue shape

- **Open pull requests.** Delivery is parallel, merging is serial. Without a cap the queue of
  open pull requests grows, branches go stale against the trunk and every one pays for
  re-merges. Stop assigning new claims above the cap; assign fix and land work instead.
- **The merger.** Exactly one, and never started while another may still be running.

## Open questions

1. **How a result gets back.** Headless invocation with a JSON event stream works as a
   transport and exposes progress and account limits; whether the final structured result is in
   the stream is still open. See `docs/findings/headless-assignment.md`.
2. **Who surveys.** A session on the control node (reuses the project's survey as is) or a
   plain script calling the project's listing commands (cheaper, no model call). Either way
   the survey needs a cheap bulk read or a cache: per-item reads cost an API call each.
3. **Orchestrators that cannot be told "do not merge" or "only these items".** Fall back to the
   project's narrower stage commands, or ask the project to add the two switches.
