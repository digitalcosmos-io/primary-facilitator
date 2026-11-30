#@ node Lab machines: record, enrol over SSH, check, forget
.PHONY: node-add node-check node-enroll node-forget node-list node-poweroff node-reboot node-reserve node-resume node-wake

node-add: ## Record a machine: NAME=lab-host-a ADDR=192.0.2.11 SSH_USER=agent [ROLE=agent|ssh-only] [RESERVE_CPU=1 RESERVE_MEM=2Gi]
	@scripts/node.sh add

node-check: ## Read-only table: is every node reachable and fit to join
	@scripts/node.sh check

node-enroll: ## Create the fleet key, copy it to the nodes (asks the password once), optionally install the sudo rule joining needs [SUDO_RULE=1]
	@scripts/node.sh enroll

node-forget: ## Remove this machine's key and sudo rule from NODE=<name> and drop it from the configuration
	@scripts/node.sh forget

node-list: ## The machines recorded in the local configuration
	@scripts/node.sh list

node-poweroff: ## Power off every cluster node, never the primary (asks to confirm) [NODE=… FORCE=1 CONFIRM=yes]
	@scripts/node.sh poweroff

node-reboot: ## Reboot every cluster node, never the primary, and wait until each is Ready again [NODE=… FORCE=1 CONFIRM=yes]
	@scripts/node.sh reboot

node-reserve: ## Change what NODE=<name> keeps back from test jobs: RESERVE_CPU=1 RESERVE_MEM=2Gi (apply with cluster-join)
	@scripts/node.sh reserve

node-resume: ## Put machines back into scheduling after they were powered off and switched on again [NODE=…]
	@scripts/node.sh resume

node-wake: ## Switch cluster nodes on with wake-on-LAN, wait for them and put them back into scheduling [NODE=…]
	@scripts/node.sh wake
