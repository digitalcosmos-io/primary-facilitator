# Security

primary-facilitator is built for **a lab you own, on a network you trust, with machines
dedicated to it**. It is not hardened for shared or hostile networks. Read this before running
it on machines that hold anything else you care about.

## What `node-prepare` changes on a machine

Only when you run it: it installs the packages named in `node_tools`, and writes one systemd
unit, marked as this tool's, that sets the processor governor and loads a fan driver at start.
`make node-fan LEVEL=…` writes one value, the fan's lowest speed, never below what the machine
had. `make node-prepare UNDO=1` removes the unit.

## What a client's key can do on the primary

`make client-add` writes one line into the `authorized_keys` of the user it runs as, marked
`primary-facilitator-client:<name>`, with `restrict` and a forced command. That key cannot open
a shell or forward anything. It can push commits into the primary's copy of a project and ask
for runs of them: so a client can make the lab **run code of its choosing**, as any operator
can. Give a key only to a machine you would let run jobs. A client can push only to a ref
of its own and cannot read a repository back over that key. Its jobs can: every job may fetch any
commit of its project, other clients' included, and every image built from one is in the open
registry (below). A key is **not bound to one project**: a client that knows a project's name can
send a commit for it, and its jobs then get that project's secrets. `make client-limit` bounds how many runs a client
has at once. `make client-remove` deletes the line and stops keeping the commits the client sent.

Two things a client can ask for run **on the primary itself**:

- **The build of the runner image.** Every project's jobs run in an image the primary's Docker
  builds, and the commit's `image_setup` script runs in that build: as root inside a build
  container, with the network, not as a user of the machine.
- **A pipeline run**, refused by default. It builds the commit's images with the command the
  manifest names (`pipeline_build`), outside any container, as the user the primary runs as, and
  applies the commit's own cluster manifests with the cluster's administrator rights. Either is a
  login on the primary by another name, so it needs `client_pipeline_build = 1`. Set it only for
  machines you would give a login there.

What a commit's manifest says is held to its own project: it must name the project it was sent to,
a secret file must be inside that project's secrets, a link in `.primary-facilitator/` is not
followed, and a stage that may not run on the primary cannot label itself onto it.

## What a pipeline run does to its nodes

For the length of a run it puts one taint on each node of the pipeline, with this tool's own
key (`primary-facilitator/pipeline`), and removes it at the end. New pods of anything else in
the cluster that do not tolerate it wait; pods already running are not touched, and nothing
outside the cluster on those machines is affected.

## What a pipeline run leaves on the primary

A run and a waiting request are processes of the user who asked, detached from the terminal.
Their logs, verdicts, claims and the queue are plain files under `config/local/pipelines/`,
readable by that user: a log holds whatever the project's build and stages print.

## What it does to your machines, and what that means

| It does | So |
|---|---|
| Keeps one SSH key, with no passphrase, that logs in to every enrolled machine (`config/local/ssh/`) | Whoever reads that directory controls the lab. The primary is the most sensitive machine you have |
| Optionally installs **full passwordless sudo** for the enrolment user on a node (`SUDO_RULE=1`, off by default) | Anyone who becomes that user on the node is root there. Use dedicated machines |
| Downloads the k3s installer and runs it **as root** on the primary and on every node | You are trusting the k3s project's installer and the network path to it |
| Runs an image registry on the primary: **plain HTTP, no password**, reachable from the LAN | Anyone on the LAN can list, download, replace and delete its images: push one that jobs will then run, or read what a project put in its own. A project's `pipeline_build` images hold its code |
| With `image_cache_port` set, runs a cache of the public registry on a second port: **plain HTTP, no password**, reachable from the LAN | Anyone on the LAN can download through it and see which public images it holds |
| Gives a stage that starts containers a **privileged** Docker daemon in its pod | A stage's code can take over the node it runs on. Only run code you would run on that machine anyway |
| With `primary_schedulable = 1`, runs test jobs on the primary too, after the test nodes | A job's code runs in a container on the machine that holds every credential. A stage with a privileged daemon is kept off it unless `primary_privileged_jobs = 1`, which is a login on the primary by another name for whoever can send a commit |
| Runs the stage container without the runtime's AppArmor profile (unprivileged, no privilege escalation) | Needed so a process can signal its own children on some nodes; one layer of confinement less |
| Keeps a cluster-admin kubeconfig on the primary (`config/local/state/kubeconfig`) | Any process on the primary running as you, including an AI agent, can do anything in the cluster |
| Serves a project's repository to its jobs: the `.git` directory only, never the working tree, behind a network policy that admits only that project's namespace | Code and history are readable by every job of that project, and by nothing else in the cluster (images built from it are another matter: see the registry). Gitignored files in your checkout are not exposed |

## What it never does

- Store a password, a token or a key in the repository or in an image.
- Pass a secret as a command-line argument, print one, or include one in `DRY_RUN` output.
- Touch a k3s, a registry mapping or a sudo rule it did not write itself.
- Read or write a project's backlog, or push to its repository.

## Secrets of a project

Files a project's stages need are loaded into the cluster only when its profile names them, from
`config/local/secrets/<project>/`. Loading them copies them to every node that runs a job of that
project. Decide per file; do not load production credentials into a lab.

The services of a pipeline's stack get their own: `pipeline.env` and the files named by
`pipeline_secret_file.<id>.source`, from the same directory, as two Secrets in the pipeline's
namespace for the length of one run. The secrets of the jobs are not given to the stack. Names
appear in plans and logs; contents do not.

## Reporting a problem

Report it privately: on the repository's **Security** tab, **Report a vulnerability**; or through
the contact page of the maintainer's site, named in `NOTICE`. Please do not open a public issue
for something exploitable. Say which version (`primary-facilitator version`) and what an attacker
needs to start with. Fixes go into the newest version only; older ones get none.
