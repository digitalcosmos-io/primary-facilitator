#@ dev Working on this repository
.PHONY: dev-lint dev-okf dev-test

dev-lint: ## Run shellcheck over scripts/ and tests/ (uses a container if shellcheck is not installed)
	@if command -v shellcheck >/dev/null; then shellcheck -x scripts/*.sh scripts/lib/*.sh tests/*.sh runners/image/*.sh consumer/*.sh && python3 -c 'import ast, sys; [ast.parse(open(f).read(), f) for f in sys.argv[1:]]' bin/pf scripts/check-okf.py; \
	else docker run --rm -v "$(CURDIR):/mnt:ro" -w /mnt koalaman/shellcheck:stable -x scripts/*.sh scripts/lib/*.sh tests/*.sh; fi

dev-okf: ## Check the knowledge graph: references and paths resolve, every command, script and directory has a node
	@scripts/check-okf.py

dev-test: ## Run the tests: primary-* in a temporary directory, node-* against disposable SSH hosts (needs Docker)
	@scripts/check-okf.py --quiet
	@tests/okf.sh
	@tests/primary-init.sh
	@tests/project.sh
	@tests/test-run.sh
	@tests/pf.sh
	@tests/consumer.sh
	@tests/image.sh
	@tests/node-enrolment.sh
