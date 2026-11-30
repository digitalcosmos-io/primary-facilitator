# Runbook 4 — Run and read a verification

Day to day. **State: proven.** Run `primary-facilitator` from anywhere inside the project (a worktree counts).
The same exists as `make test-*` in this repository with `PROJECT=<name>`.

## Before starting several runs

```sh
primary-facilitator discover     # usable / not usable: <reason>
primary-facilitator capacity     # free per machine; per stage: the size it would get, how many fit now
```

"would queue" means nothing is free for that stage: starting more runs of it gains nothing.

## Start a run

```sh
primary-facilitator run <stage>                    # the commit you are on; it does not need to be pushed
primary-facilitator run <stage> --ref <commit>     # another commit of this repository
primary-facilitator run <stage> --size large       # insist on a size instead of taking what fits
primary-facilitator run <stage> --priority land    # jump the queue (new < fix < land); never stops a running run
primary-facilitator run <stage> --detach           # submit and return
primary-facilitator run <stage> --json             # one JSON object with the verdict on standard output
```

The first run after the profile or the runner changed rebuilds and pushes the image first; that
takes a minute or two and is printed.

## Read the result

| Exit code | Verdict | Meaning | What to do |
|---|---|---|---|
| 0 | `passed` | The stage's command succeeded | — |
| the stage's own (1–89, 94+) | `failed` | The code under test failed the stage | Read the log; fix the code |
| 90 | `infrastructure` | The commit could not be fetched | Runbook 6 |
| 91 | `infrastructure` | Bad job input (a secret file not mounted, a bad setting) | `make project-check` |
| 92 | `infrastructure` | The job's Docker daemon did not start | Run again; then runbook 6 |
| 93 | `infrastructure` | No verdict: out of memory, over the time limit, image not pullable, node lost | The line before says which |
| 3 | — | No usable facilitator | `primary-facilitator discover` gives the reason |

**90 to 93 are never about the code.** Do not change code because of them.

## Find a run again

```sh
primary-facilitator status            # runs of this project: stage, size, state, machine, seconds
primary-facilitator logs <run id>     # from the pod, or from the copy kept on the primary once it is gone
primary-facilitator cancel <run id>
make test-queue      # across projects: free capacity, running / pending, why a run waits
```

Logs are kept under `config/local/state/runs/<project>/`. Pods are removed a day after a run.
