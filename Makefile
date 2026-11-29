# primary-facilitator — operator commands. Runbook: docs/cluster-bootstrap.md
#
# Common variables:  DRY_RUN=1 (print what would run, change nothing)   NODE=<name> (one node only)

.DEFAULT_GOAL := help
CLUSTER := scripts/cluster.sh

export NAME ADDR SSH_USER ROLE RESERVE_CPU RESERVE_MEM NODE DRY_RUN SUDO_RULE
export PRIMARY_ADDR PRIMARY_SCHEDULABLE K3S_VERSION K3S_CHANNEL CLUSTER_CIDR SERVICE_CIDR CONFIRM

.PHONY: help node-add node-enroll node-check node-forget \
        cluster-init cluster-join cluster-status cluster-leave cluster-destroy dev-lint

# Every target is named <group>-<action>. `make help` lists groups, and targets within a group,
# in alphabetical order; a new group needs one "#@ <group> <title>" line here.
#@ cluster The k3s test cluster on enrolled nodes
#@ dev Working on this repository
#@ node Lab machines: record, enrol over SSH, check, forget

help:
	@echo "Usage: make <target> [VAR=value …]    DRY_RUN=1 prints what would run    NODE=<name> limits to one node"
	@grep -hE '^[a-z0-9]+-[a-z0-9-]+:.*## ' $(MAKEFILE_LIST) | sort | awk -F ':.*## ' ' \
	  NR == FNR { if ($$0 ~ /^#@ /) { split($$0, t, " "); title[t[2]] = substr($$0, length(t[2]) + 5) } next } \
	  { g = $$1; sub(/-.*/, "", g); if (g != last) { printf "\n%s — %s\n", g, title[g]; last = g } \
	    printf "  %-17s %s\n", $$1, $$2 }' $(firstword $(MAKEFILE_LIST)) -
	@echo
	@echo "First cluster: node-add (per machine) -> node-enroll -> node-check -> cluster-init -> cluster-join -> cluster-status"

node-add: ## Record a machine: NAME=lab-host-a ADDR=192.0.2.11 SSH_USER=agent [ROLE=agent|ssh-only] [RESERVE_CPU=1 RESERVE_MEM=2Gi]
	@$(CLUSTER) node-add

node-enroll: ## Create the fleet key, copy it to the nodes (asks the password once), install the sudo rule [SUDO_RULE=0 to skip]
	@$(CLUSTER) node-enroll

node-check: ## Read-only table: is every node reachable and fit to join
	@$(CLUSTER) node-check

node-forget: ## Remove this machine's key and sudo rule from NODE=<name> and drop it from the list
	@$(CLUSTER) node-forget

cluster-init: ## Install the k3s server on this machine [PRIMARY_ADDR=… K3S_VERSION=… PRIMARY_SCHEDULABLE=1]
	@$(CLUSTER) cluster-init

cluster-join: ## Install the k3s agent on every checked node and join it
	@$(CLUSTER) cluster-join

cluster-status: ## Nodes, readiness, allocatable vs. requested CPU and memory
	@$(CLUSTER) cluster-status

cluster-leave: ## Drain NODE=<name>, remove it from the cluster and uninstall k3s there
	@$(CLUSTER) cluster-leave

cluster-destroy: ## Remove k3s from every node and from this machine (asks to confirm)
	@$(CLUSTER) cluster-destroy

dev-lint: ## Run shellcheck over scripts/
	shellcheck scripts/*.sh
