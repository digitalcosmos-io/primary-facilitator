# The manual baseline

The hand-run setup this project automates, described generically. Part A is what phase 1 has to
reproduce from a central point; part B is what later resists containerisation.

## How it works by hand

- Several machines in a lab (mostly Ubuntu servers, possibly a macOS machine for platform
  builds), each a complete, hand-built development host: a clone of the project, its own Docker
  daemon and local service stack, and every provider signed in.
- The project is designed to be run, tested and operated on **one local machine by one human**.
  Each lab machine is simply another such machine.
- The operator SSHes into each machine, opens `tmux`, starts the agent CLI in the project
  directory and starts the project's backlog loop. The machine then works on its own: reads the
  shared backlog on the code host, claims an item, works in a git worktree, runs the gates
  locally, opens a pull request.
- Machines do not talk to each other. Cross-machine coordination is the claim on the code host,
  plus whatever the operator tells each session by typing into it.

## A. What the operator does by hand today (phase 1 automates this)

| Task | By hand | Pain observed |
|---|---|---|
| Start work | SSH in, tmux, start agent, type the loop command | Repeated per machine; the loop ends with its terminal and can expire after days |
| See what is happening | Attach to each tmux pane in turn | The project's "who is doing what" board is per machine; nothing shows the fleet |
| Split work | Tell each session which kinds of items to take ("lanes") | Lanes live in prose and in session memory; nothing enforces them or survives a restart |
| Serial duties | Tell one session it is the only one that merges | A freeze or role change reaches only the sessions on one machine |
| Match work to machines | Learn by failure that a machine cannot verify some part of the project | Missing gitignored inputs, missing tools, wrong OS — found mid-ticket, not up front |
| Prioritise | Type an ordered list of items or PRs into one orchestrating session | The orchestrator is itself a session that can end |
| Stop safely | Ask each session to finish what it has in hand | No fleet-wide drain |
| Clean up | Notice claims whose session died and release them | Staleness is judged by age, by hand |
| Share limits | All machines use one code-host account | The hourly API quota is shared and has been exhausted by polling |
| Avoid rework | Keep the number of open PRs low so branches do not go stale | Parallel delivery outruns serial merging; branches need repeated re-merges from trunk |
| Reach machines | Password SSH, per-machine aliases | Not scriptable until key auth is set up; machines may be asleep or off the network |

## B. What resists containerisation (phase 2 onwards)

| Area | By hand | Needed for a runner |
|---|---|---|
| Agent sign-in | Interactive browser login stored in the user's home | Long-lived token or mounted credential file |
| Code host CLI | Token in a desktop keyring | Token via environment, same scopes |
| Git transport | SSH key plus a host alias baked into the remote URL | Deploy key or token; no dependence on the operator's SSH aliases |
| Cloud CLI | User login that periodically demands interactive re-authentication | Service account or workload identity |
| Machine setup | Project setup script that asks for confirmation on a TTY | Non-interactive setup path |
| Permission mode | Per machine, in the agent's user settings; can drift during a session | Set declaratively at runner start |
| Command sandboxing | OS-level sandbox needing unprivileged user namespaces | Must work inside the runner, or be replaced by the runner boundary |
| Local test stack | One Compose stack per host, fixed names and ports, serialised by a host-wide lock | A private stack per runner on its own Docker daemon |
| Host-local coordination | Lock files and a session board under the user's home / main checkout | Fine within one runner; across runners only the code host counts |
| Claim identity | Hostname recorded in the claim | Stable unique runner id used as hostname |
| Gitignored inputs | Copied by hand into each clone | Delivered as secrets at bootstrap |
| Toolchain | Installed by hand, versions drift between machines | Declared and built into the image |
| Resources | Parallel verification can exhaust memory; disks fill with worktrees and images | Per-runner limits; pruning |
