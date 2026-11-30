# primary-facilitator.mk — include this from your project's Makefile, next to primary-facilitator.sh.
#
#   include tools/primary-facilitator/primary-facilitator.mk
#
#   verify-unit:        ## Unit tests: on the cluster when a facilitator is usable, else here
#   	$(call on-primary-facilitator,unit,$(MAKE) test-unit)
#
# The first argument is the stage name from .primary-facilitator/project.conf; the second is the
# command that runs the same stage locally. PRIMARY_FACILITATOR_MODE=local|facilitator|auto overrides.

HELPER := $(dir $(lastword $(MAKEFILE_LIST)))primary-facilitator.sh
on-primary-facilitator = bash $(HELPER) run $(1) -- $(2)

.PHONY: primary-facilitator-status
primary-facilitator-status: ## Where a verification stage would run right now, and why
	@bash $(HELPER) status
