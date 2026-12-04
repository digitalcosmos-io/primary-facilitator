# primary-facilitator — operator commands. Runbook: docs/cluster-bootstrap.md
#
# Every target is named <group>-<action> and lives in make/<group>.mk, which also carries the
# group's title on a "#@ <group> <title>" line. `make help` lists groups, and targets within a
# group, in alphabetical order; the variables a target takes, written in [brackets] at the end
# of its description, are printed on a line of their own.
#
# Settings come from config/local/cluster.conf (gitignored); a VAR=value here overrides it.
# Common variables:  DRY_RUN=1 (print what would run, change nothing)   NODE=<name> (one node only)

.DEFAULT_GOAL := help

export NAME ADDR SSH_USER ROLE RESERVE_CPU RESERVE_MEM NODE DRY_RUN SUDO_RULE
export PRIMARY_ADDR PRIMARY_SCHEDULABLE K3S_VERSION K3S_CHANNEL CLUSTER_CIDR SERVICE_CIDR CONFIRM AGENT_CLI CODE_HOST_CLI REGISTRY_PORT IMAGE_CACHE_PORT PRIMARY_MIN_FREE_DISK BIN_DIR TO ON_PRIMARY STAGES IMAGE AS NODES ACCEPT KEEP SHOW LEVEL FAN_WORK_PERCENT FAN_AUTO UNDO NODE_TOOLS NODE_CPU_GOVERNOR PROJECT CHECKOUT REPOSITORY FORCE REF STAGE SIZE PRIORITY WAIT RUN RUN_TTL_HOURS CLIENT_KEY MAX_RUNS REQUEST PRIMARY PORT FROM SAME_MACHINE PROMPT DIR FRESH VERDICT_REUSE

include make/*.mk

.PHONY: help
help:
	@echo "Usage: make <target> [VAR=value …]    DRY_RUN=1 prints what would run    NODE=<name> limits to one node"
	@grep -hE '^[a-z0-9]+-[a-z0-9-]+:.*## ' $(MAKEFILE_LIST) | sort | awk -F ':.*## ' ' \
	  FILENAME != "-" { if ($$0 ~ /^#@ /) { split($$0, t, " "); title[t[2]] = substr($$0, length(t[2]) + 5) } next } \
	  { g = $$1; sub(/-.*/, "", g); if (g != last) { printf "\n%s — %s\n", g, title[g]; last = g } \
	    d = $$2; o = ""; if (match(d, /( \[[^]]*\])+$$/)) { o = substr(d, RSTART + 1); d = substr(d, 1, RSTART - 1) } \
	    printf "  %-22s %s\n", $$1, d; if (o != "") printf "  %-22s %s\n", "", o }' $(MAKEFILE_LIST) -
	@echo
	@echo "First cluster: primary-init -> primary-check -> node-add (per machine) -> node-enroll -> node-check -> cluster-init -> cluster-join -> cluster-registry -> cluster-status"
