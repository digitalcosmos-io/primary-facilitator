# primary-facilitator.mk — include this from your project's Makefile, next to primary-facilitator.sh.
#
#   include tools/primary-facilitator/primary-facilitator.mk
#
#   verify-unit:        ## Unit tests: on the cluster when a primary-facilitator is usable, else here
#   	$(call on-primary-facilitator,unit,$(MAKE) test-unit)
#
# The first argument is the stage name from .primary-facilitator/project.conf; the second is the
# command that runs the same stage locally. How much goes to the cluster is a level: off,
# landing, heavy, busy, all (the default) or only. Set it in the manifest (offload = …, and
# stage.<name>.offload = never | heavy | always | only), for a session (PRIMARY_FACILITATOR_OFFLOAD=…)
# or on one call, which overrules the rest:
#
#   make verify-unit PRIMARY_FACILITATOR_OFFLOAD=off
#   $(call on-primary-facilitator,unit,$(MAKE) test-unit,--offload only --priority land)
#
# Take your project's own test lock inside the second argument, not around this call.
#
# Every name this file defines starts with primary-facilitator or PRIMARY_FACILITATOR_.

PRIMARY_FACILITATOR_HELPER := $(dir $(lastword $(MAKEFILE_LIST)))primary-facilitator.sh
on-primary-facilitator = bash $(PRIMARY_FACILITATOR_HELPER) run $(3) $(1) -- $(2)
# The commit through a pipeline (the whole test stack on the cluster), else the local command:
#   verify-stack:
#   	$(call on-primary-facilitator-pipeline,$(MAKE) test-stack)
on-primary-facilitator-pipeline = bash $(PRIMARY_FACILITATOR_HELPER) pipeline $(2) -- $(1)

.PHONY: primary-facilitator-status
primary-facilitator-status: ## Where a verification stage would run right now, and why [STAGE=<name>]
	@bash $(PRIMARY_FACILITATOR_HELPER) status $(STAGE)

.PHONY: primary-facilitator-audit
primary-facilitator-audit: ## What keeps this project's work off the cluster: kit, manifest, unwrapped targets that start containers (read-only; exit 1 when something is missing)
	@if command -v primary-facilitator >/dev/null 2>&1; then primary-facilitator project audit; else echo "no primary-facilitator installed on this machine: nothing to audit"; fi
