#@ project Projects the facilitator runs: register, check against the contract, prepare the cluster
.PHONY: project-add project-capacity project-check project-list project-sync

project-add: ## Create a profile: NAME=example-project [CHECKOUT=~/src/example-project] [REPOSITORY=…]
	@scripts/project.sh add

project-capacity: ## Read-only: free capacity per node, and which size of each stage a run would get now [PROJECT=…]
	@scripts/project.sh capacity

project-check: ## Read-only table: what the project provides of the contract, and what is missing [PROJECT=…]
	@scripts/project.sh check

project-list: ## The registered projects
	@scripts/project.sh list

project-sync: ## Create the project's namespace and quota on the cluster and load its secrets [PROJECT=…]
	@scripts/project.sh sync
