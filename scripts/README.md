# Scripts

Run on the primary facilitator, one script per `make` group (`make/<group>.mk`); `make help`
lists the commands. Procedures: `docs/runbooks/`.

```
primary.sh        primary-*: local configuration, fleet key, readiness of this machine, backup, restore
node.sh           node-*: record machines, enrol them over SSH, check, prepare, benchmark, power, forget
cluster.sh        cluster-*: install, join, inspect and remove the k3s test cluster; registry; usage
project.sh        project-*: register a project, check it against the contract, prepare the cluster
image.sh          image-*: build the test-job image from the profile, push it to the cluster registry
test.sh           test-*: run a commit's stages as jobs on the cluster; status, logs, wait, cancel, queue
pipeline.sh       pipeline-*: divide a stack among nodes, apply, render; one commit through a pipeline as
                  a run of the primary; the claim on a pipeline; the queue of a project (request);
                  status, wait, logs, cancel, release
pipeline-plan.py  the division dialog behind pipeline-plan
queue.py          the queue in plain words: each waiting run's place, what it waits behind, where and
                  when it is expected, the nodes it can never go to (queue, test-queue, a follower)
report.py         what the recorded runs of the last hours say, and what the failed ones failed on
                  (cluster-report)
client.sh         client-*: operator machines that use the cluster through the primary: add, limit,
                  list, remove (on the primary); init, check, leave (on the operator machine)
session.sh        session-*: agent sessions in tmux that outlive a terminal
wake.py           wake a machine over the network
check-okf.py      the gate over the knowledge graph (make dev-okf)
lib/common.sh     shared: local configuration, SSH transport, dry-run, node selection, cluster access
lib/project.sh    shared by project.sh, image.sh, test.sh and pipeline.sh: reading a profile, stage
                  sizes, node capacity
```

The command a project's workflow uses is `bin/primary-facilitator` (Python, standard library
only); it calls these scripts. On an operator machine that is a client it passes the request
to the primary instead.
