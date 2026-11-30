#@ primary This machine: the primary facilitator
.PHONY: primary-check primary-init primary-install-cli primary-uninstall-cli

primary-check: ## Read-only table: does this machine have what the primary needs (tools, ports, address, configuration)
	@scripts/primary.sh check

primary-init: ## Create the local configuration, the fleet key and record this machine's address [PRIMARY_ADDR=…]
	@scripts/primary.sh init

primary-install-cli: ## Put the primary-facilitator command, and its short alias pf, on PATH (links in ~/.local/bin) so projects can discover this installation [BIN_DIR=…]
	@scripts/primary.sh install-cli

primary-uninstall-cli: ## Remove the command links and the discovery file
	@scripts/primary.sh uninstall-cli
