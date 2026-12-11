#@ image The image a project's test jobs run in
.PHONY: image-build image-list image-mirror image-prune image-prune-commits image-push

image-build: ## Build the runner image from the profile's base, packages and setup script [PROJECT=… FORCE=1]
	@scripts/image.sh build

image-list: ## Runner images per project: built here, present in the cluster registry
	@scripts/image.sh list

image-mirror: ## Put IMAGE=<an image on this machine> into the cluster registry for a project's jobs to pull [AS=name:tag PROJECT=…; AGAIN=1: every image mirrored before, after the cluster was formed again]
	@scripts/image.sh mirror

image-prune: ## Remove this machine's copies of a project's older runner images; the current one stays [PROJECT=…]
	@scripts/image.sh prune

image-prune-commits: ## Remove a project's per-commit image tags of commits older than KEEP_DAYS from the cluster registry [PROJECT=… KEEP_DAYS=7 REMOVE_UNKNOWN=1 GC=1]
	@scripts/image.sh prune-commits

image-push: ## Push the runner image to the cluster registry [PROJECT=…]
	@scripts/image.sh push
