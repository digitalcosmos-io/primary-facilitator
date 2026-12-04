#@ test Verification as jobs on the cluster: one commit, one stage, one pod
.PHONY: test-cancel test-logs test-queue test-run test-status test-wait

test-cancel: ## Stop and remove a run: RUN=<id> [PROJECT=…]
	@scripts/test.sh cancel

test-logs: ## The log of a run: RUN=<id> [PROJECT=…]
	@scripts/test.sh logs

test-queue: ## Free capacity per node; running, pending, passed and failed runs per project; why a run waits
	@scripts/test.sh queue

test-run: ## Run a commit's stages on the cluster and wait for the verdict [REF=HEAD STAGE=… STAGES="a b" SIZE=… PRIORITY=new|fix|land WAIT=0 FRESH=1 ON_PRIMARY=1 PROJECT=…]
	@scripts/test.sh run

test-status: ## Runs of a project: stage, size, state, node, duration [PROJECT=…]
	@scripts/test.sh status

test-wait: ## Follow a run submitted earlier to its end and exit with its code: RUN=<id> [PROJECT=…]
	@scripts/test.sh wait
