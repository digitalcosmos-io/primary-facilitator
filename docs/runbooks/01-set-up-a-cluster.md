# Runbook 1 — Set up a cluster

From nothing to a cluster that can run jobs. **State: proven** on a primary and four machines.
Background: `../cluster-bootstrap.md`. Read `../../SECURITY.md` first.

## Before you start

| You need | Check |
|---|---|
| A primary: Linux on x86-64 with Docker and `sudo` | step 2 tells you what is missing |
| Lab machines: Linux, a static address each, an SSH server, a user with `sudo` | you can `ssh user@address` with a password |
| The lab machines reach the internet | the k3s installer is downloaded on each |
| Free disk on the primary | at least 20 GB; see "Disk on the primary" in runbook 5 |

Clone this repository on the primary and run every command below from it. The clone **is** the
installation: the commands, the configuration (`config/local/`) and running jobs' followers use
it, so keep it where it can stay. `git pull` updates it.

## Steps

| # | Run | You should see |
|---|---|---|
| 1 | `make primary-init` | `primary initialised`, and the address the nodes will reach this machine on. Wrong address: `make primary-init PRIMARY_ADDR=<address>` |
| 2 | `make primary-check` | No `FAIL` row, last line `ready`. Fix each `FAIL` row; it names the fix. `agent-cli` and `code-host-cli` may stay `warn`: no stage needs them |
| 3 | `make node-add NAME=lab-host-a ADDR=192.0.2.11 SSH_USER=agent` — once per machine | `recorded lab-host-a`. Optional: `RESERVE_CPU=`, `RESERVE_MEM=` for what the machine keeps back for other work |
| 4 | `make node-enroll SUDO_RULE=1` | A password prompt, once; then per machine `enrolled` and `installed /etc/sudoers.d/primary-facilitator`. Different passwords: run it once per machine with `NODE=` |
| 5 | `make node-check` | A table, every machine `ready` |
| 6 | `make cluster-init` **(sudo)** | `k3s server … is up on <address>` |
| 7 | `make cluster-join NODE=<the smallest machine>` | `joined and Ready` |
| 8 | `make cluster-status` | Two nodes `Ready`. On the joined machine, check that whatever else runs there still works |
| 9 | `make cluster-join` | Every remaining machine `joined and Ready` |
| 10 | `make cluster-registry` | `registry ready`, and per machine `registry mapping written` |
| 11 | `make cluster-status` | All nodes `Ready`, last line `registry: up on port …` |
| 12 | `make primary-install-cli` | `installed <bin>/primary-facilitator (alias: pf) -> …`; then `primary-facilitator version` works from any directory |

`SUDO_RULE=1` in step 4 gives the enrolment user **full passwordless sudo** on the machine. It
is what lets step 7 install k3s unattended. Without it, step 5 says the machine cannot join.

## If a step fails

- **Step 4, `could not install the key`**: wrong password, or password login is disabled on the
  machine. The message shows what SSH said. Safe to repeat.
- **Step 5, `not ready`**: the row says why (sudo asks for a password, a port in use, a k3s this
  tool did not install, an address inside the pod range).
- **Step 6 or 7 stops half-way**: run it again; both are safe to repeat.
- **Step 10, optional image cache**: set `image_cache_port = 5001` (any free port) in
  `config/local/cluster.conf` before this step and it also runs a cache of the public image
  registry on this machine. Jobs and nodes then download a public image once for the whole lab,
  and fall back to the internet if the cache is down. It uses disk on this machine. Clearing the
  setting and repeating the step removes the cache again.
- **Step 11, `registry: deployed but not answering`**: runbook 6, "The registry does not answer".

## Undo

`make cluster-destroy` removes k3s from every machine and from the primary, **and the registry's
images with it** (`/var/lib/primary-facilitator` on the primary); then `make node-forget
NODE=<name>` per machine removes the key and the sudo rule. A cluster formed again starts with
an empty registry: per project `make image-build image-push PROJECT=…`, and `make image-mirror
AGAIN=1 PROJECT=…` for the images mirrored before (each mirror is written down under
`config/local/state/mirrors/`, which `primary-backup` keeps). **Written, not yet
run for real.**
