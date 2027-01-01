#@ dev Working on this repository
.PHONY: dev-lint dev-okf dev-test dev-verify dev-workflow

dev-lint: ## Run shellcheck (warnings and errors) over every script and parse the Python files
	@if command -v shellcheck >/dev/null; then shellcheck --severity=warning -x scripts/*.sh scripts/lib/*.sh tests/*.sh runners/image/*.sh consumer/*.sh && python3 -c 'import ast, sys; [ast.parse(open(f).read(), f) for f in sys.argv[1:]]' bin/primary-facilitator scripts/check-okf.py scripts/wake.py scripts/pipeline-plan.py scripts/registry-prune.py scripts/queue.py scripts/report.py tests/fake-kubectl.py; \
	else docker run --rm -v "$(CURDIR):/mnt:ro" -w /mnt koalaman/shellcheck:stable --severity=warning -x scripts/*.sh scripts/lib/*.sh tests/*.sh; fi

dev-okf: ## Check the knowledge graph: references and paths resolve, every command, script and directory has a node
	@scripts/check-okf.py

dev-test: ## Run the tests: primary-* in a temporary directory, node-* against disposable SSH hosts (needs Docker)
	@scripts/check-okf.py --quiet
	@tests/okf.sh
	@tests/primary-init.sh
	@tests/project.sh
	@tests/test-run.sh
	@tests/stop.sh
	@tests/verdicts.sh
	@tests/image-prune-commits.sh
	@tests/cluster-report.sh
	@tests/cli.sh
	@tests/client.sh
	@tests/client-ssh.sh
	@tests/consumer.sh
	@tests/project-audit.sh
	@tests/run-stage.sh
	@tests/image.sh
	@tests/node-enrolment.sh
	@tests/pipeline.sh

dev-workflow: ## Print the workflows of the knowledge graph, or one of them step by step with what follows and what stops a loop [NAME=…]
	@scripts/check-okf.py --workflow $(NAME)

dev-verify: ## The whole local pipeline, in order: lint, the knowledge graph, every test. Nothing runs on the code host
	@$(MAKE) --no-print-directory dev-lint
	@$(MAKE) --no-print-directory dev-okf
	@$(MAKE) --no-print-directory dev-test
	@echo "verified: lint, knowledge graph and tests all pass"
