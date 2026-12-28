#!/usr/bin/env python3
# The cluster of tests/stop.sh and tests/verdicts.sh: one file per job in $K, its fields as JSON. What
# its pod is doing is written by the test: echo Running >JOB.phase, or "Failed 2", "Failed 137 OOMKilled".
# JOB.evicted: an earlier pod of the job was lost with its node. .down: the cluster does not answer.
# .refuse: it takes no job, or none whose name ends as the file says.
import json, os, re, sys, time
K = os.environ["K"]
a = sys.argv[1:]
line = " ".join(a)
if os.environ.get("ASKED"): open(os.environ["ASKED"], "a").write("asked\n")
def jobs(ns):
    out = []
    for n in sorted(os.listdir(K)):
        if n.startswith(".") or n.endswith((".phase", ".evicted")): continue
        try: j = json.load(open(os.path.join(K, n)))
        except (OSError, ValueError): continue
        try: said = open(os.path.join(K, n + ".phase")).read().split()
        except OSError: said = []
        j["phase"] = said[0] if said else "Pending"
        j["code"] = said[1] if len(said) > 1 else {"Succeeded": "0", "Failed": "1"}.get(j["phase"], "")
        j["reason"] = said[2] if len(said) > 2 else {"Succeeded": "Completed", "Failed": "Error"}.get(j["phase"], "")
        if j["ns"] == ns or "-A" in a: out.append(j)
    return out
def drop(n):
    for e in ("", ".phase", ".evicted"):
        try: os.remove(os.path.join(K, n + e))
        except OSError: pass
def missing(n):
    sys.stderr.write(f'Error from server (NotFound): jobs.batch "{n}" not found\n')
    sys.exit(1)
if os.path.exists(os.path.join(K, ".down")): sys.exit(1)
ns = a[a.index("-n") + 1] if "-n" in a else ""
if "apply" in a:
    y = sys.stdin.read()
    if "kind: PriorityClass" in y: sys.exit(0)
    g = lambda k: (re.search(r"primary-facilitator/" + k + r': "?([^",}]*)"?', y) or [None, ""])[1]
    name = re.search(r"^  name: (.*)$", y, re.M)[1]
    if os.path.exists(os.path.join(K, ".refuse")) and name.endswith(open(os.path.join(K, ".refuse")).read().strip()): sys.exit(1)
    j = {"name": name, "ns": re.search(r"^  namespace: (.*)$", y, re.M)[1], "created": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
         "priority": re.search(r"priorityClassName: (.*)", y)[1],
         "image": (re.search(r"image: \S*?([^/\s]+/[^/\s]+-runner:[^\s\"]+)", y) or [None, ""])[1],
         "shards": re.search(r'PRIMARY_FACILITATOR_SHARDS, value: "(.*?)"', y)[1],
         **{k: g(k) for k in ("group", "client", "session", "branch", "stage", "size", "ref", "pipeline-run")}}
    with open(os.path.join(K, "." + name), "w") as f: json.dump(j, f)
    os.rename(os.path.join(K, "." + name), os.path.join(K, name))
    sys.exit(0)
sel = dict(p.split("=") for p in a[a.index("-l") + 1].split(",") if "=" in p) if "-l" in a else {}
sel = {k.replace("primary-facilitator/", ""): v for k, v in sel.items()}
mine = [j for j in jobs(ns) if sel.get("group", j["group"]) == j["group"] and sel.get("run", j["name"]) == j["name"]]
word = a[a.index("get") + 1] if "get" in a else a[a.index("delete") + 1] if "delete" in a else ""
if "delete" in a:
    if word == "job":
        for j in mine if "-l" in a else [j for j in jobs(ns) if j["name"] == a[a.index("job") + 1]]:
            drop(j["name"]); print(f'job.batch "{j["name"]}" deleted')
    sys.exit(0)
if "logs" in a:
    n = next(x for x in a if x.endswith("-pod"))[:-4]
    while "-f" in a and any(j["name"] == n and j["phase"] == "Running" for j in jobs(ns)): time.sleep(0.2)
    sys.exit(0)
if word == "jobs":
    for j in mine:
        ended = j["phase"] in ("Succeeded", "Failed")
        if ".status.ready" in line:
            if not ended and j["phase"] == "Pending": print(j["priority"])
        elif "nodeSelector" in line:
            print("|".join([j["name"], j["group"] or j["name"], j["client"], j["session"], j["priority"], j["stage"], j["created"], j["ref"],
                            j["branch"], j["pipeline-run"], "", "1" if ended else ""]))
        elif "priorityClassName" in line: print(j["name"], j["priority"], j["branch"] or "-", j["session"] or "-", j["size"] or "-", j["client"] or "-", "registry/image:abc123")
        elif "if not (or" in line: print("" if ended else j["name"], end=" ")
        else: print(j["name"])
elif word == "job":
    n = a[a.index("job") + 1]
    j = next((j for j in jobs(ns) if j["name"] == n), None)
    if not j: missing(n)
    if "PRIMARY_FACILITATOR_SHARDS" in line: print(j["shards"], end="")
    elif "containers[0].image" in line: print("registry.primary-facilitator.internal/primary-facilitator/example-project-runner:abc123", end="")
    elif '"Complete"' in line: print("True" if j["phase"] in ("Succeeded", "Failed") else "", end="")
    elif "succeeded" in line: print(n + "|" + ("1" if j["phase"] in ("Succeeded", "Failed") else ""), end="")
    elif "initContainers" in line: print(f'{j["stage"]}|{j["size"]}|1+|1Gi+|{j["created"]}')
    elif "primary-facilitator/ref" in line: print(f'{j["stage"]}|{j["size"]}|{j["ref"]}')
    elif "go-template" in line: print(j["stage"])
    elif "containers[?" in line: print(j["size"], "registry/image:abc123", j["client"], end="")
    elif "-o name" in line: print("job.batch/" + n)
elif word == "pods":
    if "nodeName" in line and "creationTimestamp" in line and "go-template" in line:
        for j in mine: print(f'{j["name"]}|{j["stage"]}|{j["phase"]}|{"-" if j["phase"] == "Pending" else "lab-host-a"}|{j["created"]}|||')
    elif "DisruptionTarget" in line:
        for j in mine:
            if os.path.exists(os.path.join(K, j["name"] + ".evicted")): print(j["name"], "Failed 137 Error True")
            print(j["name"], j["phase"], j["code"], j["reason"])
    elif "go-template" in line and "status.phase" in line:
        for j in mine: print(f'{j["name"]}|{j["phase"]}')
    elif "nodeName" in line: print("lab-host-a" if mine and mine[0]["phase"] != "Pending" else "", end="")
    elif mine: print(mine[-1]["name"] + "-pod", end="")
elif word == "pod":
    n = a[a.index("pod") + 1][:-4]
    j = next((j for j in jobs(ns) if j["name"] == n), None)
    if not j: missing(n)
    if "{.status.phase}" in line: print(j["phase"], end="")
    elif "go-template" in line: print(f'lab-host-a|{j["stage"]}|{j["size"]}|1+|1Gi+|{j["created"]}|{j["created"]}|{j["created"]}')
    elif "exitCode" in line: print(j["code"], end="")
    elif "terminated.reason" in line: print(j["reason"], end="")
    elif "nodeName" in line: print("lab-host-a", end="")
elif word == "nodes" and "json" in a:
    print(json.dumps({"items": [{"metadata": {"name": "lab-host-a", "labels": {"primary-facilitator/role": "test"}}, "spec": {},
                                 "status": {"conditions": [{"type": "Ready", "status": "True"}]}}]}))
