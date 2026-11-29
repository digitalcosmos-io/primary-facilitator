# Scripts

`cluster.sh` — runs on the primary facilitator, behind the `make node-*` and `make cluster-*`
targets: enrols lab machines over SSH and forms the k3s test cluster. See
`docs/cluster-bootstrap.md`.

Node-side helpers are not implemented yet. Planned: `node-check.sh` (is this machine reachable and fit to work:
tmux, agent CLI, sign-ins, memory, disk) and, from phase 2, `node-bootstrap.sh` (install Docker
and prerequisites on a fresh Ubuntu LTS server).
