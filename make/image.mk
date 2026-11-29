#@ image The image a project's test jobs run in
.PHONY: image-build image-list image-prune image-push

image-build: ## Build the runner image from the profile's base, packages and setup script [PROJECT=… FORCE=1]
	@scripts/image.sh build

image-list: ## Runner images per project: built here, present in the cluster registry
	@scripts/image.sh list

image-prune: ## Remove this machine's copies of a project's older runner images; the current one stays [PROJECT=…]
	@scripts/image.sh prune

image-push: ## Push the runner image to the cluster registry [PROJECT=…]
	@scripts/image.sh push
