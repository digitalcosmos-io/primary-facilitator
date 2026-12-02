#@ pipeline A project's test stack divided among the nodes, service by service
.PHONY: pipeline-apply pipeline-cancel pipeline-list pipeline-logs pipeline-plan pipeline-release pipeline-remove pipeline-render pipeline-request pipeline-run pipeline-status pipeline-wait

pipeline-apply: ## Create or update the standing part with Terraform: namespace, quota, division, node marks: NAME=pipeline-1
	@scripts/pipeline.sh apply

pipeline-cancel: ## Stop the run that holds a pipeline (its test jobs and its stack go, the pipeline is free), or take a waiting request out of the queue: NAME=pipeline-1 | REQUEST=<id>
	@scripts/pipeline.sh cancel

pipeline-list: ## The pipelines: project, nodes, services, whether applied, free or taken, which service is on which node
	@scripts/pipeline.sh list

pipeline-logs: ## The log of a pipeline's newest run, or of one named in pipeline-status: NAME=pipeline-1 [RUN=…]
	@scripts/pipeline.sh logs

pipeline-plan: ## Dialog: propose a division of the project's services among the nodes, move them, accept: NAME=pipeline-1 [PROJECT=…] [NODES="a b"] [ACCEPT=1]
	@scripts/pipeline.sh plan

pipeline-release: ## Give back a pipeline nobody is working on: a stack that was kept, or a run that is gone: NAME=pipeline-1
	@scripts/pipeline.sh release

pipeline-remove: ## Remove a pipeline, its namespace and everything running in it: NAME=pipeline-1 [CONFIRM=yes]
	@scripts/pipeline.sh remove

pipeline-render: ## Write the division as a kustomize overlay over the stack the project ships: NAME=pipeline-1 [REF=… for the form one commit's run applies]
	@scripts/pipeline.sh render

pipeline-request: ## Ask for a commit to go through whichever pipeline of the project is free first; waits its turn, joins a run or a request of the same commit: [PROJECT=…] [REF=HEAD] [KEEP=1] [WAIT=0]
	@scripts/pipeline.sh request

pipeline-run: ## One commit through the pipeline, as a run of the primary that outlives this terminal: images, stack, test stages, one verdict, stack removed: NAME=pipeline-1 [REF=HEAD] [KEEP=1] [WAIT=0]
	@scripts/pipeline.sh run

pipeline-status: ## Who holds each pipeline, for which commit, since when, at which step; the requests that wait; with NAME= its last runs too [NAME=pipeline-1]
	@scripts/pipeline.sh status

pipeline-wait: ## Follow a pipeline's run to its end and exit with its code: NAME=pipeline-1 [RUN=…]
	@scripts/pipeline.sh wait
