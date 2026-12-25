# 8. Operator machines, sessions, and moving the primary

The primary is the one machine that owns the lab: it holds the cluster's credentials, the image
registry and the queue. Everything else is one of two things:

| A machine is | It | Set up with |
|---|---|---|
| a **node** | lends processor and memory to the cluster (Linux only) | `node-add`, `node-enroll`, `cluster-join` — runbooks 1 and 2 |
| a **client** | is where an operator and their agent sessions work; it asks the primary to run a commit and gets the verdict back. Any system with Python 3, git and ssh, macOS included | this runbook |

A machine can be both (a laptop that lends capacity while it is docked and is only a client
when it is away). The primary itself can be a dedicated machine nobody sits at.

The three kinds of machine, and where work for the cluster goes:

```
operator machine (a person, agent sessions)  --ssh, one restricted key-->  primary  --k3s-->  nodes
   primary-facilitator run unit                                            builds, submits,     run the job
   the commit travels with the request                                     streams the verdict
```

An operator machine never talks to a node and holds no cluster credentials. A cluster command
typed there (`make test-queue`, `make cluster-status`, …) stops with a line saying it belongs on
the primary.

State: clients, serve, restore and sessions are tested (`tests/client.sh`), and the path from a
client to a primary also over a real SSH connection to a disposable host
(`tests/client-ssh.sh`). In use on a lab: a macOS and a Linux client verify a project's
commits through the primary. Not yet used for real: the limit per client, a pipeline asked for
by a client, and moving the primary.

## How a client talks to the primary

One outgoing SSH connection from the client to the primary, with a key that may do exactly one
thing there: start `primary-facilitator serve`. No shell, no forwarding. Through it the client

1. pushes the commit under test into a repository the primary keeps per project
   (`config/local/state/sources/<project>`), so the commit need not be on a code host;
2. asks one of: `discover`, `capacity`, `run`, `status`, `queue`, `logs`, `cancel`, `wait`, `pipeline`, `benchmark`, `stack`, `stop`.

The primary reads the project's manifest from that commit, builds the image if the manifest
changed, submits the job and streams the log and the exit code back. On the client the
project's helper and `make` targets are unchanged: the same command, the same exit codes.

The commit is pushed with `discover`, `capacity`, `run`, `stack` and `pipeline request`. The
project's own `pre-push` hook is not run for it. A
question about runs (`status`, `queue`, `logs`, `wait`, `cancel`, `stop`, `benchmark`, `pipeline status`) sends
none: the primary answers it with the project as the commit this client last sent describes it,
so a run can be followed or stopped after the checkout has moved to another commit.

When the primary cannot be reached the command answers "not usable" (exit 94) and the project's
helper runs the stage locally, as on a machine with no facilitator at all.

## Make an operator machine a client

On the operator machine, in a clone of this repository:

```sh
make client-init PRIMARY=agent@192.0.2.10      # NAME=<this machine> PORT=<ssh port> if needed
```

It creates a key for this machine, links the command into `~/.local/bin` and prints one line.

Before you start, on the operator machine:

| Needs | Check | If not |
|---|---|---|
| Python 3, git, ssh, make | `python3 --version && git --version && make --version` | macOS: `xcode-select --install` brings all of them |
| `~/.local/bin` on `PATH` | `echo $PATH` | add `export PATH="$HOME/.local/bin:$PATH"` to your shell profile (macOS: `~/.zprofile`) and open a new terminal; until then `primary-facilitator` is "command not found" |
| the primary reachable over SSH | `ssh <user>@<primary address> true` asks for a password or logs in | the primary must run an SSH server and be on the same network |
| a clone of the project, on a commit that carries `.primary-facilitator/project.conf` | `ls .primary-facilitator` in the project | take a branch from the project's current main line |

Nothing else of this repository is run on a client: no `primary-init`, no `node-*`, no
`cluster-*`. An agent session there works in the project, not here; this clone only provides
the command. State: proven on Linux and on macOS.

A machine that was a **node** becomes a client by leaving the cluster first (runbook 2, "Remove
a machine": `cluster-leave`, `node-prepare UNDO=1`, `node-forget`), then `client-init` on it.
Run `client-init` as the user who will work there, not as root: the key and the settings go to
that user's home.
Run that line on the primary:

```sh
make client-add NAME=lab-client CLIENT_KEY='ssh-ed25519 AAAA… primary-facilitator-client:lab-client'   # MAX_RUNS=<n> to limit it
```

Back on the operator machine:

```sh
make client-check                              # the primary answers this client
cd ~/src/example-project && primary-facilitator discover
```

| On the primary | |
|---|---|
| `make client-list` | the clients, the runs each has now, its limit, and the projects each has sent a commit of |
| `make client-limit NAME=lab-client MAX_RUNS=2` | at most two runs of this client at once, working or waiting for a node; `0` is no limit. A run cut into shards is one run, and a stack the client keeps is none |
| `make client-remove NAME=lab-client` | take the access away; runs it started finish; the commits it sent are no longer kept (git drops them after its usual two weeks, so a run still waiting can fetch its commit) |
| `make test-status` | column FROM says which client started a run |

On the operator machine, `make client-leave` removes its key and settings.

A limit for every client that has no number of its own is `client_max_runs` in
`config/local/cluster.conf` (0, the default, is no limit). A request beyond the limit is
answered "not usable" (exit 94), so the project's helper runs that stage on the operator
machine instead of queueing it. The limit is checked when a run is asked for: one request that
names several stages counts as it is submitted, not before.

`run --changed` works from a client: the project's `changed_stages` command runs on the
operator machine, where the working tree is, and the primary is asked for the stages it names.

## A pipeline run asked for from a client

For a project whose test stack is divided among the nodes (runbook 7), in the project on the
operator machine:

```sh
primary-facilitator pipeline request        # this commit through the first free pipeline; waits its turn
primary-facilitator pipeline status         # who holds the project's pipelines, what waits, who asked
primary-facilitator pipeline wait           # follow the run or request of this commit again
primary-facilitator pipeline cancel         # stop it, or take it out of the queue
```

The request joins the queue of the primary under the client's name. Closing the laptop leaves
it there; `pipeline wait` or asking again picks it up. Two machines asking for the same commit
get one run.

- A client sees only its project's pipelines and can stop only what it asked for; the operator
  on the primary can stop anything (`make pipeline-cancel`).
- A client cannot keep a stack (`--keep`): a kept stack holds the pipeline against everyone.
- A request counts against the client's limit on runs.
- **A client's pipeline request needs your word.** A pipeline run builds the commit's images with
  the command the manifest names (`pipeline_build`), on the primary itself, outside any container,
  and applies the commit's own cluster manifests with administrator rights. For a commit a
  client sent, that is code of the client's choosing running as your user on the machine that
  owns the lab. It is refused ("not usable") until you set `client_pipeline_build = 1` in
  `config/local/cluster.conf`, also for a stack of public images.

What a client cannot do: change the lab, move a branch or another client's commit in the primary's
copy of a project, or choose `--on-primary`. Its key is not bound to one project: it can send a
commit for any project whose name it knows, and that project's secrets reach its jobs.
A project used from a client must ship its manifest (`.primary-facilitator/project.conf`);
secrets and quotas for it stay in the primary's local profile.

## A stack from a client

For a project that declares `stack.*` (`docs/stacks-for-clients.md`), in the project on the
operator machine:

```sh
primary-facilitator stack up                  # this commit's stack, on a node; one per client and project
primary-facilitator stack open                # its stack.ports on this machine's localhost, until Ctrl-C
primary-facilitator stack exec api -- make seed   # a command in a service; input is passed through
primary-facilitator stack status | logs [SERVICE] | down
```

`stack open` stops with `localhost:<port> cannot be opened here` when something on the client
already uses the port (a local stack): stop it first. Names such as `ui.<project>.local` need a
line in `/etc/hosts` pointing them at `127.0.0.1`. State: built and tested without a cluster;
not yet run from a client on a lab.

## Sessions that outlive your terminal

For work started on the primary itself, or on any machine you reach over SSH: the agent runs in
a detached terminal (tmux) and keeps running when you log out.

```sh
make session-start NAME=first PROJECT=example-project     # DIR=<a worktree>  PROMPT='…'
make session-list
make session-attach NAME=first                            # leave it running with Ctrl-b d
make session-stop NAME=first
```

The agent started is `agent_cli` of the configuration. Only sessions this tool started are
listed or stopped. What a session works on is yours and the project's business: nothing here
picks work.

## Move the primary to another machine

A cluster is formed around one address, so the cluster itself does not move: the configuration
does, and the cluster is formed again. Jobs are short-lived and nothing of value lives in the
old cluster; images are rebuilt from the profiles.

| Step | Where | Command |
|---|---|---|
| 1 | old primary | `make primary-backup TO=<a directory outside the repository>` |
| 2 | old primary | `make cluster-destroy` — removes k3s from every node and from this machine; nodes stay enrolled |
| 3 | new primary | clone this repository, copy the archive over by your own means (it holds keys) |
| 4 | new primary | `make primary-restore FROM=<archive>` — configuration, fleet key, profiles, secrets, pipelines; not the old cluster's credentials |
| 5 | new primary | `make primary-init`, `make primary-check`, `make node-check` |
| 6 | new primary | `make cluster-init`, `make cluster-join`, `make cluster-registry`, `make primary-install-cli`; per project `make image-build image-push PROJECT=…` and, for its images mirrored before, `make image-mirror AGAIN=1 PROJECT=…` (the images must be on this machine: build or copy them over first) |
| 7 | new primary | `make client-add …` for each operator machine; `make pipeline-apply NAME=…` for each pipeline |
| 8 | the old primary, now an operator machine | `make primary-uninstall-cli`, then `make client-init PRIMARY=<user>@<new primary>` |
| 9 | optional: the old primary also lends capacity | on the new primary: `make node-add`, `make node-enroll`, `make cluster-join NODE=<it>`; when it leaves the desk: `make node-poweroff NODE=<it>` or simply unplug it, and `make node-resume NODE=<it>` when it is back |

Restoring on the same machine (a reinstall) keeps the cluster: `make primary-restore FROM=…
SAME_MACHINE=1`.

## Troubleshooting

| What you see | Cause | Do |
|---|---|---|
| `not usable: the primary at … cannot be used: network…` / `network or host: …` / `host: …` | nothing answered: primary off, asleep, another network, or no sshd on the port | `ping` the primary; switch it on or rejoin its network |
| `not usable: the primary at … cannot be used: auth: …` | the primary answered and refused the key, or its host key changed | `make client-check`; on the primary `make client-list`, `make client-add` |
| `a client may ask for: …` | something other than the command used the client's key | the key only serves the command; use a login of your own for a shell |
| `this machine is a client of the primary at … and holds no cluster of its own` | a cluster command (`make test-*`, `make cluster-*`) typed on an operator machine | run it on the primary; in a project use `primary-facilitator run`, `status`, `logs` |
| `client … already has N run(s) on the cluster and its limit is N` | the client's limit | wait for a run to end, or on the primary `make client-limit NAME=… MAX_RUNS=…`; the helper has already run the stage locally |
| `a pipeline builds on the primary itself and applies the commit's own cluster manifests, and the operator has not allowed that` | a pipeline request from a client | on the primary, if you trust that machine with a shell there: `client_pipeline_build = 1` in `config/local/cluster.conf` |
| `commit … was sent as project … and its manifest names '…'` | the `name` in the commit's manifest is another project's | give the manifest the project's own name |
| `… hidden ref` when pushing to the primary by hand | a client may move only its own ref | use `primary-facilitator run`, which sends the commit |
| `commit … was asked for by …; only that machine, or the operator on the primary, can stop it` | `pipeline cancel` from another client | ask them, or `make pipeline-cancel NAME=…` on the primary |
| `commit … has not reached the primary` | `status`, `queue`, `logs`, `wait`, `cancel` or `benchmark` before any `discover` or `run` of this project from this client; or `pipeline wait` / `pipeline cancel` for a commit never requested. (After a first `discover` or `run` these questions are answered wherever the checkout has moved to; a primary older than this fix refused them after every new commit or pull, and took `--ref <the commit that was sent>`.) | run `primary-facilitator discover` in the project once |
| A script that runs the command in the background stops silently when a key is pressed, or the next command of a script gets no input | a copy of the command older than this fix let its connection to the primary read the terminal | update the installation on the client (`git pull` in its clone); the command now gives that connection no input. In your own scripts, start background parts with `</dev/null` |
| Every `discover`, or `status` of the project's helper, takes on a client as long as the project's checks | a copy of the command older than this fix ran the project's `pre-push` hook each time it sent a commit | update the installation on the client (`git pull` in its clone) |
| The first run from a client takes long | the whole history of the project is pushed once | later pushes send only new commits |
