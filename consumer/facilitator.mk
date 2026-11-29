# facilitator.mk — include this from your project's Makefile, next to facilitator.sh.
#
#   include tools/facilitator/facilitator.mk
#
#   verify-unit:        ## Unit tests: on the cluster when a facilitator is usable, else here
#   	$(call on-facilitator,unit,$(MAKE) test-unit)
#
# The first argument is the stage name from .facilitator/project.conf; the second is the
# command that runs the same stage locally. VERIFY_EXECUTOR=local|facilitator|auto overrides.

FACILITATOR_SH := $(dir $(lastword $(MAKEFILE_LIST)))facilitator.sh
on-facilitator = bash $(FACILITATOR_SH) run $(1) -- $(2)

.PHONY: facilitator-status
facilitator-status: ## Where a verification stage would run right now, and why
	@bash $(FACILITATOR_SH) status
