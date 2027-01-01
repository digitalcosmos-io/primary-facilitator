#@ cluster The k3s test cluster on enrolled nodes
.PHONY: cluster-destroy cluster-init cluster-join cluster-leave cluster-registry cluster-report cluster-services cluster-status cluster-upgrade cluster-usage

cluster-destroy: ## Remove k3s from every node and from this machine (asks to confirm)
	@scripts/cluster.sh destroy

cluster-init: ## Install the k3s server on this machine [PRIMARY_ADDR=… K3S_VERSION=… PRIMARY_SCHEDULABLE=1]
	@scripts/cluster.sh init

cluster-join: ## Install the k3s agent on every checked node and join it
	@scripts/cluster.sh join

cluster-leave: ## Drain NODE=<name>, remove it from the cluster and uninstall k3s there
	@scripts/cluster.sh leave

cluster-registry: ## Run the image registry on this machine and point every node at it [REGISTRY_PORT=5000] [IMAGE_CACHE_PORT=]
	@scripts/cluster.sh registry

cluster-report: ## Read-only: the machines and the queue now, and the runs of the last HOURS: pass rate, times and waits per day, stage and node, and what each failed run failed on, marked when the same commit also passed [HOURS=72] [PROJECT=…]
	@HOURS="$(HOURS)" PROJECT="$(PROJECT)" scripts/cluster.sh report

cluster-services: ## Apply the base manifests: namespace and priority classes for test runs
	@scripts/cluster.sh services

cluster-status: ## Nodes, readiness, allocatable vs. requested CPU and memory, registry
	@scripts/cluster.sh status

cluster-upgrade: ## Upgrade k3s: this machine first, then each node drained, upgraded and checked before the next [K3S_VERSION=… FORCE=1 CONFIRM=yes]
	@scripts/cluster.sh upgrade

cluster-usage: ## Read-only: per machine, what jobs reserved next to real load, memory, swap, temperature and fan; notes swapping, overloaded, hot, no-fan-reading, busy-outside-the-cluster [NODE=…]
	@scripts/cluster.sh usage
