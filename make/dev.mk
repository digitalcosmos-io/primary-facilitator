#@ dev Working on this repository
.PHONY: dev-lint dev-test

dev-lint: ## Run shellcheck over scripts/ and tests/ (uses a container if shellcheck is not installed)
	@if command -v shellcheck >/dev/null; then shellcheck -x scripts/*.sh scripts/lib/*.sh tests/*.sh; \
	else docker run --rm -v "$(CURDIR):/mnt:ro" -w /mnt koalaman/shellcheck:stable -x scripts/*.sh scripts/lib/*.sh tests/*.sh; fi

dev-test: ## Run the node commands end to end against disposable SSH hosts (needs Docker)
	@tests/node-enrolment.sh
