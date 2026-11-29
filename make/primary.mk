#@ primary This machine: the primary facilitator
.PHONY: primary-check primary-init

primary-check: ## Read-only table: does this machine have what the primary needs (tools, ports, address, configuration)
	@scripts/primary.sh check

primary-init: ## Create the local configuration, the fleet key and record this machine's address [PRIMARY_ADDR=…]
	@scripts/primary.sh init
