#!/usr/bin/env python3
"""The gate over the knowledge graph in okf/ and in every <dir>/okf/. Standard library only.

It holds, and exits 1 naming every violation:
  integrity   every .jsonld parses; every @id is defined once; every reference (subsystem,
              partOf, enforcedBy, schema:hasPart, relatesTo[].target) names a defined node;
              every relatesTo edge is an object with predicate and target
  paths       every path and source a node names exists in the tree
  coverage    a command node's description is the text after '##' of its make target;
              every make target, every script under scripts/ and bin/, every test under tests/ and every
              tracked top-level directory has a node in the root graph; every command node is
              a real target
  names       no identifier abbreviates the project's name or calls it just "facilitator"
  no hosted   there is no pipeline for the code host to run (.github/workflows)
  sub-graphs  a <dir>/okf/ graph defines ids only under its own prefix, and what it references
              under primary-facilitator: resolves in the root graph

Usage: scripts/check-okf.py [--root DIR] [--quiet]
"""
import glob
import json
import os
import re
import sys

args = sys.argv[1:]
root = args[args.index("--root") + 1] if "--root" in args else os.path.join(os.path.dirname(__file__), "..")
quiet = "--quiet" in args
os.chdir(root)
errors = []
REF_KEYS = ("subsystem", "partOf", "enforcedBy")
SUB_PREFIX = {"runners/okf": "run:", "config/okf": "cfg:"}


def load(path):
    try:
        with open(path) as handle:
            return json.load(handle).get("@graph", [])
    except (OSError, ValueError) as exc:
        errors.append(f"{path}: does not parse: {exc}")
        return []


def refs(node):
    for key in REF_KEYS:
        value = node.get(key)
        for item in value if isinstance(value, list) else [value] if value else []:
            yield key, item
    for part in node.get("schema:hasPart", []):
        yield "schema:hasPart", part.get("@id") if isinstance(part, dict) else part
    for edge in node.get("relatesTo", []):
        if not isinstance(edge, dict) or "predicate" not in edge or "target" not in edge:
            errors.append(f"{node.get('@id')}: a relatesTo edge must be an object with predicate and target: {edge!r}")
            continue
        yield "relatesTo", edge["target"]


graphs = {"okf": sorted(glob.glob("okf/*.jsonld") + glob.glob("okf/entities/*.jsonld"))}
for sub in sorted(glob.glob("*/okf")):
    graphs[sub] = sorted(glob.glob(f"{sub}/*.jsonld"))

nodes, where = {}, {}
for name, files in graphs.items():
    for path in files:
        if path.endswith("context.jsonld"):
            load(path)
            continue
        for node in load(path):
            ident = node.get("@id")
            if not ident:
                errors.append(f"{path}: a node without @id")
            elif ident in nodes:
                errors.append(f"{path}: {ident} is already defined in {where[ident]}")
            else:
                nodes[ident], where[ident] = node, path
            prefix = SUB_PREFIX.get(name, "primary-facilitator:")
            if ident and not ident.startswith(prefix):
                errors.append(f"{path}: {ident} must use this graph's own prefix {prefix}")
    if name != "okf" and name not in SUB_PREFIX:
        errors.append(f"{name}: a graph in a directory the gate does not know; add its prefix to SUB_PREFIX and to every context")

if not nodes:
    errors.append("the graph is empty")

for ident, node in nodes.items():
    for key, target in refs(node):
        if target not in nodes:
            errors.append(f"{where[ident]}: {ident} {key} -> {target}, which no graph defines")
    for key in ("path", "source"):
        value = node.get(key)
        for item in value if isinstance(value, list) else [value] if value else []:
            if not os.path.exists(item):
                errors.append(f"{where[ident]}: {ident} names {key} {item}, which does not exist")

paths = {node.get("path") for node in nodes.values() if node.get("@id", "").startswith("primary-facilitator:")}
targets, described = set(), {}
for mk in sorted(glob.glob("make/*.mk")):
    with open(mk) as handle:
        text = handle.read()
    group = os.path.basename(mk)[:-3]
    if not re.search(rf"(?m)^#@ {group} \S", text):
        errors.append(f"{mk}: no '#@ {group} <title>' line")
    for match in re.finditer(r"(?m)^([a-z0-9-]+):.*## (.*)$", text):
        target = match.group(1)
        targets.add(target)
        described[target] = match.group(2)
        if not target.startswith(group + "-"):
            errors.append(f"{mk}: target {target} is not named {group}-<action>")
commands = {node["label"][5:] for node in nodes.values() if node.get("kind") == "command"}
for target in sorted(targets - commands):
    errors.append(f"make target {target} has no command node (okf/entities/commands.jsonld)")
for node in nodes.values():
    if node.get("kind") == "command" and node["label"][5:] in described and node.get("description") != described[node["label"][5:]]:
        errors.append(f"command node '{node['label']}' does not carry the text its make target has after '##'")
for target in sorted(commands - targets):
    errors.append(f"command node 'make {target}' names a target that does not exist")

expected = sorted(glob.glob("scripts/*.sh") + glob.glob("scripts/*.py") + glob.glob("scripts/lib/*.sh") + glob.glob("tests/*.sh") + [f for f in glob.glob("bin/*") if os.path.isfile(f) and not os.path.islink(f)])
expected += sorted(d for d in os.listdir(".") if os.path.isdir(d) and not d.startswith(".") and os.listdir(d))
for path in expected:
    if path not in paths:
        errors.append(f"{path} has no node in the root graph")

# One name, in full: no identifier abbreviates the project or calls it just "facilitator".
# (`pf` is allowed only as the alias link bin/pf and where a text says it is that alias.)
OLD_NAMES = [
    (r"\bPF_[A-Z]", "a PF_ variable (use PRIMARY_FACILITATOR_)"),
    (r"(?<![A-Z_])FACILITATOR_[A-Z]", "a FACILITATOR_ variable (use PRIMARY_FACILITATOR_)"),
    (r"(?<![-\w])\.facilitator/", "the .facilitator/ folder (use .primary-facilitator/)"),
    (r"(?<![-\w./])pf[-/.](?!sh\b)[a-z%$<{]", "a pf- / pf/ / pf. prefix (write primary-facilitator)"),
    (r"\.pf[-.]", "a .pf- or .pf. name (write primary-facilitator)"),
    (r"(?<![-\w])facilitator\.(sh|mk)\b", "facilitator.sh / .mk (use primary-facilitator.sh / .mk)"),
    (r"\[facilitator\]", "the [facilitator] log prefix"),
]
tracked = [p for p in os.popen("git ls-files -co --exclude-standard 2>/dev/null").read().split("\n") if p]
if not tracked:  # not a git checkout (a copy of the tree): every file but the local configuration
    for folder, _dirs, names in os.walk("."):
        if folder.startswith(("./.git", "./config/local")):
            continue
        tracked += [os.path.join(folder, name)[2:] for name in names]
for path in tracked:
    if not path or path in ("LICENSE", "scripts/check-okf.py", "CHANGELOG.md", "tests/okf.sh") or os.path.islink(path) or not os.path.isfile(path):
        continue
    try:
        with open(path) as handle:
            text = handle.read()
    except (OSError, UnicodeDecodeError):
        continue
    for pattern, what in OLD_NAMES:
        found = re.search(pattern, text)
        if found:
            line = text.count("\n", 0, found.start()) + 1
            errors.append(f"{path}:{line}: {what}")

# Verification runs on the operator's machine (make dev-verify), never on the code host.
if os.path.isdir(".github/workflows") and os.listdir(".github/workflows"):
    errors.append(".github/workflows holds a pipeline: this repository is verified locally with make dev-verify, nothing runs on the code host")

if errors:
    print(f"knowledge graph: {len(errors)} problem(s)", file=sys.stderr)
    for line in errors:
        print(f"  {line}", file=sys.stderr)
    sys.exit(1)
if not quiet:
    kinds = {}
    for node in nodes.values():
        kind = node.get("kind") or node.get("@type", "?").split(":")[-1].lower()
        kinds[kind] = kinds.get(kind, 0) + 1
    print(f"knowledge graph: {len(nodes)} nodes in {len(graphs)} graph(s), all references and paths resolve")
    print("  " + ", ".join(f"{count} {kind}" for kind, count in sorted(kinds.items())))
