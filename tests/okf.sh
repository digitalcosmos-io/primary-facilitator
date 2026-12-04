#!/usr/bin/env bash
# Proves the graph gate fails what it exists to fail, on a copy of the tree.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
COPY=$PRIMARY_FACILITATOR_LOCAL_DIR/tree
mkdir -p "$COPY"
git ls-files -co --exclude-standard | while read -r f; do [ ! -e "$f" ] || printf "%s\n" "$f"; done | tar -cf - -T - | tar -xf - -C "$COPY"
gate() { python3 scripts/check-okf.py --root "$COPY"; }

expect 0 'all references and paths resolve' 'the gate passes on the tree as it is' gate
printf 'extra-thing: ## A target nobody described\n\t@true\n' >>"$COPY/make/dev.mk"
expect fail 'not named dev-<action>' 'a target outside its group is refused' gate
sed -i.bak '$d' "$COPY/make/dev.mk" && sed -i.bak '$d' "$COPY/make/dev.mk"
printf 'dev-extra: ## A target nobody described\n\t@true\n' >>"$COPY/make/dev.mk"
expect fail 'make target dev-extra has no command node' 'a new target without a node is refused' gate
sed -i.bak '$d' "$COPY/make/dev.mk" && sed -i.bak '$d' "$COPY/make/dev.mk"
: >"$COPY/scripts/new-thing.sh"
expect fail 'scripts/new-thing.sh has no node' 'a new script without a node is refused' gate
rm "$COPY/scripts/new-thing.sh"
sed -i.bak 's/^dev-lint: ## .*/dev-lint: ## A reworded description/' "$COPY/make/dev.mk"
expect fail "does not carry the text its make target has" 'a command description that drifted from the Makefile is refused' gate
mv "$COPY/make/dev.mk.bak" "$COPY/make/dev.mk"
rm "$COPY/docs/roadmap.md"
expect fail 'docs/roadmap.md, which does not exist' 'a node naming a path that is gone is refused' gate
git show HEAD:docs/roadmap.md >"$COPY/docs/roadmap.md"
sed -i.bak 's/"primary-facilitator:DevGates"/"primary-facilitator:NoSuchSubsystem"/' "$COPY/okf/entities/directories.jsonld"
expect fail 'primary-facilitator:NoSuchSubsystem, which no graph defines' 'a dangling reference is refused' gate
mv "$COPY/okf/entities/directories.jsonld.bak" "$COPY/okf/entities/directories.jsonld"
sed -i.bak 's/"@id": "run:StageRunner"/"@id": "primary-facilitator:StageRunner"/' "$COPY/runners/okf/domain.jsonld"
expect fail "must use this graph's own prefix run:" 'a sub-graph may not define a node under the root prefix' gate
mv "$COPY/runners/okf/domain.jsonld.bak" "$COPY/runners/okf/domain.jsonld"
printf 'ns=pf-$PROJECT\n' >>"$COPY/scripts/test.sh"
expect fail 'a pf- / pf/ / pf. prefix' 'an abbreviated name in an identifier is refused' gate
git show HEAD:scripts/test.sh >/dev/null 2>&1; cp scripts/test.sh "$COPY/scripts/test.sh"
printf 'export FACILITATOR_CPUS=2\n' >>"$COPY/consumer/primary-facilitator.sh"
expect fail 'a FACILITATOR_ variable' 'the bare word in a variable is refused' gate
cp consumer/primary-facilitator.sh "$COPY/consumer/primary-facilitator.sh"
mkdir -p "$COPY/.github/workflows" && echo 'name: x' >"$COPY/.github/workflows/ci.yml"
expect fail 'nothing runs on the code host' 'a pipeline for the code host is refused' gate
rm -rf "$COPY/.github"
cp okf/workflows.jsonld "$COPY/okf/workflows.jsonld.orig"
edit_workflow() { python3 - "$COPY/okf/workflows.jsonld" "$@" <<'PY'
import json, sys
path, workflow, step, key, value = sys.argv[1:6]
graph = json.load(open(path))
for node in graph["@graph"]:
    if node["@id"].endswith(workflow):
        for item in node["steps"]:
            if item["step"] == step:
                if value == "-":
                    item.pop(key, None)
                else:
                    item[key] = json.loads(value)
json.dump(graph, open(path, "w"), indent=1)
PY
}
restore_workflows() { cp "$COPY/okf/workflows.jsonld.orig" "$COPY/okf/workflows.jsonld"; }
edit_workflow WorkflowChangeHere verify stop -
expect fail 'a loop passes no step with a stop' 'a loop that does not say what stops it is refused' gate
restore_workflows
edit_workflow WorkflowDevVerify tests 'then' '["lint"]'
expect fail 'shape is dag and a step can be reached again' 'a dag that loops is refused' gate
restore_workflows
edit_workflow WorkflowDevVerify lint 'then' '["nowhere"]'
expect fail 'followed by nowhere, which is not a step of this workflow' 'a step followed by one that does not exist is refused' gate
restore_workflows
edit_workflow WorkflowPipelineRun turn 'then' '["stack"]'
expect fail 'step build is never reached' 'a step nothing leads to is refused' gate
restore_workflows
edit_workflow WorkflowDevVerify lint does '"primary-facilitator:NoSuchCommand"'
expect fail 'does -> primary-facilitator:NoSuchCommand, which no graph defines' 'a step carried out by a node that does not exist is refused' gate
restore_workflows
rm "$COPY/okf/workflows.jsonld.orig"
expect 0 'DevVerify' 'the workflows are listed' python3 scripts/check-okf.py --root "$COPY" --workflow
expect 0 'stop   Green ends the loop' 'one workflow is printed with what stops its loop' python3 scripts/check-okf.py --root "$COPY" --workflow ChangeHere
expect 0 'all references and paths resolve' 'the gate passes again once everything is restored' gate
printf 'all %d checks passed\n' "$n"
