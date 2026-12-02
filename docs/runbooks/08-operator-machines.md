# 8. Operator machines, sessions, and moving the primary

The primary is the one machine that owns the lab: it holds the cluster's credentials, the image
registry and the queue. Everything else is one of two things:

| A machine is | It | Set up with |
|---|---|---|
| a **node** | lends processor and memory to the cluster (Linux only) | `node-add`, `node-enroll`, `cluster-join` — runbooks 1 and 2 |
| a **client** | is where an operator and their agent sessions work; it asks the primary to run a commit and gets the verdict back. Any system with Python 3, git and ssh, macOS included | this runbook |

A machine can be both (a laptop that lends capacity while it is docked and is only a client
when it is away). The primary itself can be a dedicated machine nobody sits at.

State: clients, serve, restore and sessions are tested without a network (`tests/client.sh`).
None of it has run between two real machines yet.

## How a client talks to the primary

One outgoing SSH connection from the client to the primary, with a key that may do exactly one
thing there: start `primary-facilitator serve`. No shell, no forwarding. Through it the client

1. pushes the commit under test into a repository the primary keeps per project
   (`config/local/state/sources/<project>`), so the commit need not be on a code host;
2. asks one of: `discover`, `capacity`, `run`, `status`, `logs`, `wait`, `cancel`.

The primary reads the project's manifest from that commit, builds the image if the manifest
changed, submits the job and streams the log and the exit code back. On the client the
project's helper and `make` targets are unchanged: the same command, the same exit codes.

When the primary cannot be reached the command answers "not usable" (exit 94) and the project's
helper runs the stage locally, as on a machine with no facilitator at all.

## Make an operator machine a client

On the operator machine, in a clone of this repository:

```sh
make client-init PRIMARY=agent@192.0.2.10      # NAME=<this machine> PORT=<ssh port> if needed
```

It creates a key for this machine, links the command into `~/.local/bin` and prints one line.
Run that line on the primary:

```sh
make client-add NAME=lab-client CLIENT_KEY='ssh-ed25519 AAAA… primary-facilitator-client:lab-client'
```

Back on the operator machine:

```sh
make client-check                              # the primary answers this client
cd ~/src/example-project && primary-facilitator discover
```

| On the primary | |
|---|---|
| `make client-list` | the clients, and the projects each has sent a commit of |
| `make client-remove NAME=lab-client` | take the access away; runs it started finish |
| `make test-status` | column FROM says which client started a run |

On the operator machine, `make client-leave` removes its key and settings.

What a client cannot do: change the lab, read another project's secrets, choose `--on-primary`,
or run `--changed` (that command runs in a working tree, which the primary does not have).
A project used from a client must ship its manifest (`.primary-facilitator/project.conf`);
secrets and quotas for it stay in the primary's local profile.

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
| 6 | new primary | `make cluster-init`, `make cluster-join`, `make cluster-registry`, `make primary-install-cli` |
| 7 | new primary | `make client-add …` for each operator machine; `make pipeline-apply NAME=…` for each pipeline |
| 8 | the old primary, now an operator machine | `make primary-uninstall-cli`, then `make client-init PRIMARY=<user>@<new primary>` |
| 9 | optional: the old primary also lends capacity | on the new primary: `make node-add`, `make node-enroll`, `make cluster-join NODE=<it>`; when it leaves the desk: `make node-poweroff NODE=<it>` or simply unplug it, and `make node-resume NODE=<it>` when it is back |

Restoring on the same machine (a reinstall) keeps the cluster: `make primary-restore FROM=…
SAME_MACHINE=1`.

## Troubleshooting

| What you see | Cause | Do |
|---|---|---|
| `not usable: the primary at … cannot be reached or refused this client` | primary off, another network, or the key was not added | `make client-check`; on the primary `make client-list` |
| `a client may ask for: …` | something other than the command used the client's key | the key only serves the command; use a login of your own for a shell |
| `commit … has not reached the primary` | `status` or `logs` before any `discover` or `run` from this client | run `primary-facilitator discover` in the project once |
| The first run from a client takes long | the whole history of the project is pushed once | later pushes send only new commits |
