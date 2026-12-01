#@ pipeline A project's test stack divided among the nodes, service by service
.PHONY: pipeline-apply pipeline-list pipeline-plan pipeline-remove pipeline-render pipeline-run

pipeline-apply: ## Create or update the standing part with Terraform: namespace, quota, division, node marks: NAME=pipeline-1
	@scripts/pipeline.sh apply

pipeline-list: ## The pipelines: project, nodes, services, whether applied, which service is on which node
	@scripts/pipeline.sh list

pipeline-plan: ## Dialog: propose a division of the project's services among the nodes, move them, accept: NAME=pipeline-1 [PROJECT=…] [NODES="a b"] [ACCEPT=1]
	@scripts/pipeline.sh plan

pipeline-remove: ## Remove a pipeline, its namespace and everything running in it: NAME=pipeline-1 [CONFIRM=yes]
	@scripts/pipeline.sh remove

pipeline-render: ## Write the division as a kustomize overlay over the stack the project ships: NAME=pipeline-1 [REF=… for the form one commit's run applies]
	@scripts/pipeline.sh render

pipeline-run: ## One commit through the pipeline: images, the stack on its nodes, the test stages, one verdict, stack removed: NAME=pipeline-1 [REF=HEAD] [KEEP=1]
	@scripts/pipeline.sh run
