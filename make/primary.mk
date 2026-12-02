#@ primary This machine: the primary facilitator
.PHONY: primary-backup primary-check primary-init primary-install-cli primary-restore primary-uninstall-cli

primary-backup: ## Archive the local configuration (fleet key, cluster credentials, profiles, secrets) to TO=<directory>
	@scripts/primary.sh backup

primary-check: ## Read-only table: does this machine have what the primary needs (tools, ports, address, configuration)
	@scripts/primary.sh check

primary-init: ## Create the local configuration, the fleet key and record this machine's address [PRIMARY_ADDR=…]
	@scripts/primary.sh init

primary-install-cli: ## Put the primary-facilitator command, and its short alias pf, on PATH (links in ~/.local/bin) so projects can discover this installation [BIN_DIR=…]
	@scripts/primary.sh install-cli

primary-uninstall-cli: ## Remove the command links and the discovery file
	@scripts/primary.sh uninstall-cli

primary-restore: ## Put an archive of primary-backup in place here; on a new machine without the old cluster's credentials: FROM=<archive> [SAME_MACHINE=1 FORCE=1]
	@scripts/primary.sh restore
