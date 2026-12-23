#@ test Verification as jobs on the cluster: one commit, one stage, one pod
.PHONY: test-cancel test-logs test-queue test-run test-status test-stop test-wait test-stack-prune test-stacks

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

test-stop: ## Stop a run this session started, as an agent may: RUN=<id> [REASON=… REQUEUE=1 SIZE=…] | MINE=1 [STOP_STATE=pending|running OLDER_THAN=<min>] [PROJECT=…]
	@scripts/test.sh stop

test-wait: ## Follow a run submitted earlier to its end and exit with its code: RUN=<id> [PROJECT=…]
	@scripts/test.sh wait

test-stack-prune: ## Remove every project's stack unused for longer than its stack.idle_hours (each stack command does this too)
	@scripts/test.sh stack-prune

test-stacks: ## The stacks kept for clients, in every project: whose, on which node, unused for how long
	@scripts/test.sh stack-list
