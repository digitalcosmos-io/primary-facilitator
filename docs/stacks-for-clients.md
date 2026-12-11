# Design: a project's stack kept on the cluster for a client

**State: step 1 built and run on a lab** (`stack up | status | logs | exec | open | down`, idle
removal, on the primary); **step 2 built, not yet run on a lab**: the same commands from a client
(below, "From a client"); steps 3 and 4 proposed. Decided by the operator: no port forwarding on a
client's key (its ports travel as `stack connect` over the connection the client already uses),
4 hours unused, one per client and project, committed code first. What exists today is a stack inside a test job:
started, used and removed by one stage of one commit (`runbooks/03-integrate-a-project.md`,
stage C). This design is for the other reason a client machine runs Docker: someone, a person
or an agent session, needs a project's stack **running** to work against it.

## The problem

A client machine that runs no test stack any more still starts one to work: to try a change by
hand, to run a migration and look at the data, to open the application in a browser, to debug
the test that failed on the cluster. On a small machine that stack is what fills its memory and
swap, and on a machine with Docker in a virtual machine (macOS) it is slower still. The tests
already moved; the working stack has not.

## What a client gets

```sh
primary-facilitator stack up                 # the project's stack, of this commit, on a node
primary-facilitator stack status             # mine, and how long they are kept
primary-facilitator stack open               # its ports here, on this machine's localhost
primary-facilitator stack exec <service> -- <command>
primary-facilitator stack logs [<service>]
primary-facilitator stack sync               # step 3, not built: this tree's changes into the running stack
primary-facilitator stack down
```

- **`stack up`** runs one job like a test job with its own Docker daemon, on one node, sized by
  the manifest, and runs the project's `stack.command` there (for example the backend layer of
  its composition). It stays up until `stack down` or until it has been idle for
  `stack.idle_hours`. One stack per client and project at a time, by default.
- **`stack open`** makes the stack's declared ports reachable on the client's own `localhost`:
  the primary forwards to the pod, and a client's connection to the primary carries them, so
  nothing on a node listens on the network. A browser, a database tool or an agent's `curl`
  on the client uses them as if the stack were local.
- **`stack exec`** runs a command in a service of the stack (`artisan migrate`, `psql`), with
  its output on the client: what `docker exec` does today.
- **`stack sync`** (step 3, not built) sends the tree's uncommitted changes to the stack's checkout, so a service
  that reloads (a development server, an interpreter) shows them. Without it the stack shows
  the commit it was started from.

## From a client

`stack up | status | logs | exec | down` are passed to the primary like `run`, with the commit;
the stack is the client's own (one per client and project). `stack exec` passes the caller's
input, so a seed can be piped in. `stack open` keeps one SSH connection to the primary, where
the stack's ports are forwarded to free ports of the primary's loopback; each connection made to
`localhost:<port>` on the client travels as `stack connect <port>` over that same connection
(SSH multiplexing). The client's key stays restricted to `serve`: no SSH port forwarding, and
nothing listens on the network of the primary or a node. While `open` runs, the stack counts as
used (it is touched every ten minutes), so `stack.idle_hours` runs from when it closes.

Names: the facilitator does not resolve `*.<project>.local`. With the stack's proxy among the
ports (`stack.ports = https:443 http:80`), one line in the client's `/etc/hosts` per name
(`127.0.0.1 ui.example-project.local api.example-project.local`) and the stack's CA trusted on
the client make the names work as with a local stack. macOS lets any user open ports below 1024
on localhost; on Linux `sudo sysctl net.ipv4.ip_unprivileged_port_start=80` does.

## What a project declares

| Key | Says |
|---|---|
| `stack.command` | what starts the stack in the job (the project's own, e.g. `make up STACK=backend`) |
| `stack.ports` | `<name>:<port>` pairs that `stack open` forwards (`api:8080 db:5432`) |
| `stack.ready` | a command that succeeds when the stack can be used |
| `stack.size.<label>.cpus / .memory` | as for a stage |
| `stack.idle_hours` | how long an unused stack is kept (default 4) |
| `stack.cache` | as `stage.<name>.cache`, for the stack's package managers |

## What it costs the cluster, and the rules for that

A stack holds a node's share for hours, where a test run holds it for minutes. So:

- **Tests go first.** A stack runs at a priority below every test run; it waits when the lab is
  full and never delays a verdict. It is not evicted once it runs.
- **A limit per client**: one stack per client and project (built); a setting for more
  (`stack_max`) is not, and `client-limit` counts runs only.
- **Idle means gone.** No `stack open`, `exec` or `sync` for `stack.idle_hours`: the stack is
  removed, with a line in `stack status` saying why. Its data goes with it unless the project
  keeps it (next).
- **Data.** Default: a stack's databases live in the job and go with it, as in a test run. A
  project that wants them kept between stacks would name a directory as `stack.keep` (step 4,
  not built), kept per client on the node, like a cache; the next `stack up` of that client
  would prefer that node.

## What is built from what exists

| Piece | Existing part |
|---|---|
| The job, its own Docker daemon, sizes, caches, the image cache | test jobs (`inner_docker`, `stage.<name>.cache`) |
| The commit in the job | the source service a run fetches from |
| A client's request answered on the primary | `serve` (`runbooks/08-operator-machines.md`) |
| Forwarding to the client | `stack connect`, over the same multiplexed SSH connection a client already uses; the key stays restricted to `serve` |
| Who holds what, idle time, removal | the job's own annotations (`primary-facilitator/last-used`, `idle-hours`), read by `stack status` and `stack prune` |

## Order of work

1. `stack up | status | logs | down` for a commit, ports reachable on the primary only. Usable by
   an agent session on the primary at once.
2. `stack open` and `stack exec` from a client.
3. `stack sync` of a tree's changes.
4. `stack.keep` for data kept between stacks.

## What a first consuming project's stack needs

Read from one project's own description of its development stack; input for step 1, not a
decision.

- **Layers it already has.** Data (databases, a cache, a message emulator), backend (the
  application), an edge (a proxy on 80/443, a websocket server, a mail catcher), then add-ons it
  starts one by one: two front-end dev servers (about 8.3 GiB and 2.8 GiB idle), a component
  browser, a single sign-on server, a local model server (a 9 GB limit). `stack up` taking the
  project's own layer list (a layer plus add-ons) fits it without a new description.
- **Names, not ports.** Everything is reached as `https://<name>.<project>.local` through the
  proxy, with a local CA. Forwarding 443 alone may be enough, if the client resolves those names
  to `localhost` and trusts the stack's CA; `stack open` would have to say how.
- **Sync decides the gain.** Its dev servers and its application container mount the checkout
  for hot reload. Without step 3 a stack on a node serves a commit, not the person's edits; the
  memory a small machine gets back is mostly the front-end dev servers', and moving them helps
  only with sync. A stack of a commit (steps 1 and 2) still serves agents and reviews.
- **A worktree cannot start it today** (a container mounts `.git`, a file in a worktree); a
  stack built from a commit, as step 1 is, avoids that.

## For the operator to decide

- The idle time and the limit per client.
- Whether a stack may use the primary itself when the lab is off, or only the lab.
- Whether `stack sync` is worth its cost, or a stack of a pushed commit is enough at first.
