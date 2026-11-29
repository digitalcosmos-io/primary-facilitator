#@ node Lab machines: record, enrol over SSH, check, forget
.PHONY: node-add node-check node-enroll node-forget node-list

node-add: ## Record a machine: NAME=lab-host-a ADDR=192.0.2.11 SSH_USER=agent [ROLE=agent|ssh-only] [RESERVE_CPU=1 RESERVE_MEM=2Gi]
	@scripts/node.sh add

node-check: ## Read-only table: is every node reachable and fit to join
	@scripts/node.sh check

node-enroll: ## Create the fleet key, copy it to the nodes (asks the password once), install the sudo rule [SUDO_RULE=0 to skip]
	@scripts/node.sh enroll

node-forget: ## Remove this machine's key and sudo rule from NODE=<name> and drop it from the configuration
	@scripts/node.sh forget

node-list: ## The machines recorded in the local configuration
	@scripts/node.sh list
