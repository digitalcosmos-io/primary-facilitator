# Roadmap

The build order, the state of every stage and the open decisions are in one place:
`docs/implementation-plan.md`. This page is the short version.

| Track | What | State |
|---|---|---|
| Cluster | Prepare the primary, enrol lab machines, form a k3s cluster, registry and priorities | done; removal written, not yet run for real |
| Verification | Register a project, build its runner image, run its stages as jobs sized by free capacity | done for stages that need no project stack |
| Integration | `primary-facilitator`: discovery, capacity and runs for a project's own workflow; the manifest in the project | done from a real project's directory; the manifest tested against a throwaway project |
| Consumer | The consumer kit; a first real project using it end to end | kit written and tested; first project planned |
| Hardening | Storage limits and pruning, isolation between projects, retries, saved logs | partly done |
| Supervisor | An optional orchestrator for projects that have none | planned |

Where the project came from, and why it changed shape: `docs/earlier-design/README.md`.
