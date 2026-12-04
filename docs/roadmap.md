# Roadmap

The build order, the state of every stage and the open decisions are in one place:
`docs/implementation-plan.md`. This page is the short version.

| Track | What | State |
|---|---|---|
| Cluster | Prepare the primary, enrol lab machines, form a k3s cluster, registry and priorities | done; removal written, not yet run for real |
| Verification | Register a project, build its runner image, run its stages as jobs sized by free capacity | done for stages that need no project stack |
| Integration | `primary-facilitator`: discovery, capacity and runs for a project's own workflow; the manifest in the project | done from a real project's directory; the manifest tested against a throwaway project |
| Consumer | The consumer kit; a first real project using it end to end | kit written and tested; first project planned |
| Pipelines | A stack larger than one machine divided among nodes; one commit through it; a claim on the pipeline and a run owned by the primary | a run passed with a demonstration stack; claim, status, cancel, time limit and a queue of requests per project and requests through the command, from clients too, and nodes closed to other work for the length of a run, written; not yet run on a lab |
| Operator machines | Machines that use the cluster through the primary over one restricted key; a limit per client | written, tested over real SSH to a disposable host; not yet run between two machines of a lab |
| Capacity | Several clients filling the cluster: one verdict per stage and commit, sizes that match use, a size policy, every setting on the one command | designed: `docs/filling-the-cluster.md`; nothing built |
| Hardening | Storage limits and pruning, isolation between projects, retries, saved logs | partly done |
| Supervisor | An optional orchestrator for projects that have none | planned |

Where the project came from, and why it changed shape: `docs/earlier-design/README.md`.
