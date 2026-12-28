#@ node Lab machines: record, enrol over SSH, check, forget
.PHONY: node-add node-benchmark node-check node-enroll node-fan node-forget node-list node-poweroff node-prepare node-reboot node-reserve node-resume node-survey node-wake

node-add: ## Record a machine: NAME=lab-host-a ADDR=192.0.2.11 SSH_USER=agent [ROLE=agent|ssh-only] [RESERVE_CPU=1 RESERVE_MEM=2Gi]
	@scripts/node.sh add

node-benchmark: ## Measure each machine (CPU per core and all cores, memory, disk, network) and record it; SHOW=1 prints the table only [NODE=…]
	@scripts/node.sh benchmark

node-check: ## Read-only table: is every node reachable and fit to join
	@scripts/node.sh check

node-enroll: ## Create the fleet key, copy it to the nodes (asks the password once), optionally install the sudo rule joining needs [SUDO_RULE=1]
	@scripts/node.sh enroll

node-fan: ## Fan speeds and the hottest sensor per machine; LEVEL=work|idle|0-100 raises or restores the lowest fan speed [NODE=…]
	@scripts/node.sh fan

node-forget: ## Remove this machine's key and sudo rule from NODE=<name> and drop it from the configuration
	@scripts/node.sh forget

node-list: ## The machines recorded in the local configuration
	@scripts/node.sh list

node-poweroff: ## Power off every cluster node, never the primary (asks to confirm) [NODE=… FORCE=1 CONFIRM=yes]
	@scripts/node.sh poweroff

node-prepare: ## Install the measuring tools and one start-up unit (fan driver, processor governor) on each machine; UNDO=1 removes the unit [NODE=…]
	@scripts/node.sh prepare

node-reboot: ## Reboot every cluster node, never the primary, and wait until each is Ready again [NODE=… FORCE=1 CONFIRM=yes]
	@scripts/node.sh reboot

node-reserve: ## Change what NODE=<name> keeps back from test jobs: RESERVE_CPU=1 RESERVE_MEM=2Gi (apply with cluster-join)
	@scripts/node.sh reserve

node-resume: ## Put machines back into scheduling after they were powered off and switched on again; NODE=<name> also puts back one held by hand
	@scripts/node.sh resume

node-survey: ## Read-only: gather what every machine is (model, processor, memory, governor, disk, sensors, fans, tools) and keep it here
	@scripts/node.sh survey

node-wake: ## Switch cluster nodes on with wake-on-LAN, wait for them and put them back into scheduling [NODE=…]
	@scripts/node.sh wake
