# Finding: running an assignment headless

**Status: in progress.** One real assignment was started on a hand-built node; the run had not
finished when this was written. Sections marked *open* are not yet answered.

## Question

Can the control node hand a node one assignment by invoking the agent CLI non-interactively,
follow its progress, and read a structured result — instead of typing into a tmux pane and
scraping it?

## Setup

- One node, already set up for interactive use (signed in, unattended permission mode set in the
  agent's user-level settings).
- The agent CLI invoked in print mode with streaming JSON output, from the project's main
  checkout, with the project's own "deliver exactly this item, never merge" command as the prompt.
- The project command starts a multi-agent workflow that runs in the background of the session.
- Output captured to a file; nothing typed afterwards.

## Answered so far

1. **The process stays alive while the background workflow runs.** Print mode did not exit when
   the workflow was launched; it kept streaming. A wrapper can therefore treat "process exited"
   as "assignment over".
2. **The unattended permission mode carries over** from user-level settings without any flag,
   and the project's custom commands are available in print mode.
3. **Progress is machine-readable.** The stream carries events that name the workflow phase and
   the item being worked, per-step token counts, sub-task start/finish, and a version-control
   event when a branch is pushed. Node status can be derived from the stream; no pane scraping.
4. **Account limits are visible in the stream.** The CLI emits rate-limit events with the limit
   type, its status and its reset time. The dispatcher can read an account's state directly
   rather than infer it from timeouts (`docs/dispatch-model.md` → "Accounts").
5. **A first verdict is not always the true one.** The first workflow run returned "no items"
   although the named item was available; the outer session checked the item's state, concluded
   the picker had missed it, and launched a second run that took it. A dispatcher that sends one
   command and trusts the first result would have recorded the node as idle.

## Consequences for the design

- **Headless is viable as the phase 1 transport**, at least alongside tmux. Run it *inside* tmux
  (or under a service manager) so it survives the control node disconnecting, and tee the stream
  to a file on the node that `fleet status` and `fleet logs` read.
- **Keep an outer agent session per assignment**, not a bare call into the project's workflow.
  The outer session is what recovers from a spurious empty result. The dispatcher should still
  verify an "idle" verdict against the backlog before believing it: an item that was assigned,
  is still unclaimed and is still free means the assignment did not run, not that the queue is empty.
- **Parse events, not prose.** Phase names and item ids come from the project, so the profile
  must say how to recognise them (a pattern per phase), or the project must emit a result file.

## Findings about the queue, from preparing the run

- **Zone contention can dominate.** At the time of the run only about 3% of the items ready to
  start had every part of the tree they declared free; a couple of wide open pull requests held
  most of the map. In that state adding nodes adds nothing; landing the wide pull requests does.
  The dispatcher must report this plainly ("N items ready, M startable, held by …") and
  prioritise land and fix work, which is already the rule for the open-pull-request cap.
- **Some items declare nothing** about where they write. They can only be run one at a time and
  should be reported as needing a declaration.
- **A bulk read of the backlog may not exist.** The project's full export did not complete in
  five minutes; reading the declaration of each item separately cost about two seconds and one
  code-host API call per item. A central survey needs either a cheap bulk read from the project
  or its own cache keyed by each item's last-modified time.

## Open

- Whether the workflow's final structured result appears in the stream's closing record, or
  only as prose in the last message.
- Wall-clock time of one full assignment, including verification and review.
- How the process ends: clean exit code, or waiting on something.
- Whether a second assignment can be sent to the same session (stream input) or needs a new
  process, and what resuming a killed run does.
