# Scripts

Run on the primary facilitator, one script per `make` group; see `docs/cluster-bootstrap.md`.

```
primary.sh        primary-*: local configuration, fleet key, readiness of this machine
node.sh           node-*: record machines, enrol them over SSH, check, forget
project.sh        project-*: register a project, check it against the contract, prepare the cluster
test.sh           test-*: run a commit's stages as jobs on the cluster; status, logs, cancel, queue
image.sh          image-*: build the test-job image from the profile, push it to the cluster registry
cluster.sh        cluster-*: install, join, inspect and remove the k3s test cluster
lib/common.sh     shared: local configuration, SSH transport, dry-run, node selection
lib/project.sh    shared by project.sh, image.sh and test.sh: reading a profile, stage sizes, node capacity
```

Node-side helpers are not implemented yet. Planned: `node-check.sh` (is this machine reachable and fit to work:
tmux, agent CLI, sign-ins, memory, disk) and, from phase 2, `node-bootstrap.sh` (install Docker
and prerequisites on a fresh Ubuntu LTS server).
