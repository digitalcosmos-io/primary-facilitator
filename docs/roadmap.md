# Roadmap

The build order, the state of every stage and the open decisions are in one place:
`docs/implementation-plan.md`. This page is the short version.

| Track | What | State |
|---|---|---|
| Cluster | Prepare the primary, enrol lab machines, form a k3s cluster, registry and priorities | done; a running machine taken out and turned into a client, for real |
| Verification | Register a project, build its runner image, run its stages as jobs sized by free capacity | done for stages that need no project stack; a stage cut into shards spreads over nodes under one run id |
| Integration | `primary-facilitator`: discovery, capacity and runs for a project's own workflow; the manifest in the project | done from a real project's directory and from clients; a real project carries its manifest; `discover` says when its copy of the kit is behind |
| Consumer | The consumer kit; a first real project using it end to end | a first project runs its gates on the cluster from the primary and from a client, by itself and with a local run when the cluster is not usable; `project kit` and `project audit` keep it current. Kit 0.2.0 sends a whole stack through a pipeline (`primary-facilitator.sh pipeline`). Its suites that start containers run as stages with their own Docker daemon; the largest fits one node at a time and is being cut into shards; its stack is not declared for a pipeline yet (`docs/findings/a-consuming-session-observed.md`) |
| Pipelines | A stack larger than one machine divided among nodes; one commit through it; a claim on the pipeline and a run owned by the primary | a run passed with a demonstration stack; claim, status, cancel, time limit and a queue of requests per project and requests through the command, from clients too, with `--json`, and nodes closed to other work for the length of a run, written; not yet run on a lab, and no stack of a project's own images has run |
| Operator machines | Machines that use the cluster through the primary over one restricted key; a limit per client | in use: two clients, one macOS and one Linux, verify a project's commits on the cluster through the primary. The limit per client and moving the primary are tested over real SSH to a disposable host, not yet used for real |
| Capacity | Several clients filling the cluster: one verdict per stage and commit, sizes that match use, a size policy, every setting on the one command | designed: `docs/filling-the-cluster.md`; built: a stage that passed for a commit is answered from that run, and a request for one that is running follows it; `benchmark` points out a size that reserves over twice what its runs used; `capacity` for a size not yet a stage; `size_policy = throughput`, in use. `queue` says what each waiting run waits behind. Not built: the rest of the cluster's settings on `policy` (it shows `verdict_reuse`), a division from the benchmark without the dialog (`make pipeline-plan ACCEPT=1` takes the proposal as it is), a pipeline's nodes shared while it is idle, a floor on a node's measured disk for disk-heavy stages (the number of such runs per node is built: `docker_runs_per_node`) |
| Stacks for clients | A project's stack kept running on a node for a client's own work, reached from the client | step 1 (a stack for sessions on the primary) built and run on a lab; step 2 (from a client) written, not yet run from a client |
| Hardening | Storage limits and pruning, isolation between projects, retries, saved logs | partly done |
| Supervisor | An optional orchestrator for projects that have none | planned |

Where the project came from, and why it changed shape: `docs/earlier-design/README.md`.
