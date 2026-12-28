#!/usr/bin/env python3
"""The queue of the cluster in plain words: for each run that waits, its place, the nodes it can
never go to and why, what it waits behind, and the node and time it is expected to start at.

  queue.py --state DIR [--kubeconfig FILE] [--project P] [--run R] [--json] [--line]
  queue.py --capacity ROLES [--reserved] [--kubeconfig FILE]

--capacity prints, per node with one of ROLES (comma-separated) that is open to test jobs, the
line node_capacity in scripts/lib/project.sh gives: name, allocatable millicpu and MiB, free
millicpu and MiB, and when the node counts docker-runs, those allocatable and free. A node out of
scheduling or not Ready has nothing free: no run can go there now. With --reserved it keeps what
its pods leave free, for a table of what is reserved.

Read-only: it reads the nodes and pods of the cluster and the runs the primary recorded
(DIR/benchmarks/<project>/runs.tsv), and changes nothing. --line prints one line for --run, for
a follower to say while the run waits. Standard library only.

The estimate is the scheduler's order replayed: runs that wait are taken by priority, then age;
each goes to the node where it fits soonest, a running run ending after the time its stage
usually takes on that node (the median of its recent runs with a verdict there, for a stage cut
into shards of the same shard; of the stage anywhere while there are fewer than three). It is an estimate: a run that
ends early or late, or a smaller run that fits a gap first, moves it.

PRIMARY_FACILITATOR_NODES_JSON, PRIMARY_FACILITATOR_PODS_JSON and PRIMARY_FACILITATOR_NOW stand in
for the cluster and the clock, for tests.
"""
import argparse
import datetime
import json
import os
import re
import shutil
import statistics
import subprocess
import sys

LABEL = "primary-facilitator"
SLOTS = f"{LABEL}/docker-runs"  # runs with their own Docker daemon a node takes at once (docker_runs_per_node)
INF = float("inf")
ENOUGH = 3  # recorded runs of one kind that say how long the next takes
SOON = 60  # a run past its usual time is expected to end within this many seconds


def kubectl_json(kubeconfig, *args):
    tool = shutil.which("kubectl") or shutil.which("k3s")
    if not tool:
        sys.exit("queue: neither kubectl nor k3s is on PATH")
    words = [tool] + (["kubectl"] if os.path.basename(tool) == "k3s" else [])
    if kubeconfig:
        words += ["--kubeconfig", kubeconfig]
    done = subprocess.run(words + ["--request-timeout=10s"] + list(args) + ["-o", "json"],
                          capture_output=True, text=True)
    if done.returncode:
        sys.exit("queue: the cluster did not answer: " + (done.stderr.strip().splitlines() or ["?"])[-1])
    return json.loads(done.stdout)


def load(env_name, kubeconfig, *args):
    path = os.environ.get(env_name)
    if path:
        with open(path) as f:
            return json.load(f)
    return kubectl_json(kubeconfig, *args)


def cpu_m(q):
    q = str(q)
    if q.endswith("m"):
        return int(float(q[:-1]))
    return int(float(q) * 1000)


def mem_mi(q):
    q = str(q)
    units = {"Ki": 1 / 1024, "Mi": 1, "Gi": 1024, "Ti": 1024 * 1024,
             "k": 1000 / 1048576, "M": 1e6 / 1048576, "G": 1e9 / 1048576, "T": 1e12 / 1048576}
    for unit in sorted(units, key=len, reverse=True):
        if q.endswith(unit):
            return int(float(q[:-len(unit)]) * units[unit])
    return int(float(q) / 1048576)


def count(q):
    """A count as Kubernetes writes it: 3, 1k, 2M."""
    q = str(q)
    for unit, factor in (("k", 1000), ("M", 1000000)):
        if q.endswith(unit):
            return int(float(q[:-1]) * factor)
    return int(float(q))


def when(stamp):
    return datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()


def running_containers(pod):
    """The containers that run beside each other: the pod's own and its sidecars (init containers
    that keep running, as a stage's Docker daemon is)."""
    return pod["spec"].get("containers", []) + [c for c in pod["spec"].get("initContainers", []) if c.get("restartPolicy") == "Always"]


def requests(pod):
    """(CPU millis, memory MiB, docker-runs slots) the pod asks for."""
    cpu = mem = slots = 0
    for c in running_containers(pod):
        req, lim = c.get("resources", {}).get("requests", {}), c.get("resources", {}).get("limits", {})
        cpu += cpu_m(req.get("cpu", 0))
        mem += mem_mi(req.get("memory", 0))
        slots += count(req.get(SLOTS, lim.get(SLOTS, 0)))  # an extended resource may be named in limits alone
    return cpu, mem, slots


def effective(pod):
    """What the scheduler counts a pod as holding: what runs beside each other, or the largest
    init container that runs alone before them, whichever is more."""
    run = requests(pod)
    for c in pod["spec"].get("initContainers", []):
        if c.get("restartPolicy") == "Always":
            continue
        req = c.get("resources", {}).get("requests", {})
        run = (max(run[0], cpu_m(req.get("cpu", 0))), max(run[1], mem_mi(req.get("memory", 0))), run[2])
    return run


def out_of_service(node):
    """Why the scheduler gives the node nothing now (off, or held back), or None."""
    if not any(c["type"] == "Ready" and c["status"] == "True" for c in node["status"].get("conditions", [])):
        return "not ready"
    return "out of scheduling" if node["spec"].get("unschedulable") else None


def capacity(nodes_doc, pods_doc, roles, reserved=False):
    """Lines of node_capacity: the nodes with one of ROLES, less a primary still closed to test
    jobs (CriticalAddonsOnly), with what running pods of every namespace have requested."""
    held = {}
    for p in pods_doc["items"]:
        node = p["spec"].get("nodeName")
        if not node or p["status"].get("phase") in ("Succeeded", "Failed"):
            continue
        h, e = held.get(node, (0, 0, 0)), effective(p)
        held[node] = tuple(h[i] + e[i] for i in range(3))
    lines = []
    for n in sorted(nodes_doc["items"], key=lambda n: n["metadata"]["name"]):
        name = n["metadata"]["name"]
        if n["metadata"].get("labels", {}).get(f"{LABEL}/role") not in roles:
            continue
        if any(t.get("key") == "CriticalAddonsOnly" for t in n["spec"].get("taints") or []):
            continue
        a, h = n["status"]["allocatable"], held.get(name, (0, 0, 0))
        total = (cpu_m(a["cpu"]), mem_mi(a["memory"]), count(a[SLOTS]) if SLOTS in a else 0)
        free = [0, 0, 0] if out_of_service(n) and not reserved else [total[i] - h[i] for i in range(3)]
        line = f"{name} {total[0]} {total[1]} {free[0]} {free[1]}"
        if SLOTS in a:
            line += f" {total[2]} {free[2]}"
        lines.append(line)
    return lines


def shard_of(run):
    """The shard a run's id names (its -s<n>), or None."""
    found = re.search(r"-(s[0-9]+)$", run)
    return found.group(1) if found else None


def recorded(state, project, cache={}):
    """The project's recorded runs with a verdict, oldest first: (stage, node, shard, seconds)."""
    if project not in cache:
        cache[project] = []
        try:
            with open(os.path.join(state, "benchmarks", project, "runs.tsv")) as f:
                for line in f:
                    c = line.rstrip("\n").split("\t")
                    if len(c) > 9 and c[8].isdigit() and (c[9] == "passed" or c[9].startswith("exit-")):
                        cache[project].append((c[2], c[4], shard_of(c[1]), int(c[8])))
        except OSError:
            pass
    return cache[project]


def usual_seconds(state, info, node):
    """How long a run usually takes on a node: the median of its recent runs with a verdict, or
    None. Machines differ (one takes the same stage over half as long again) and so do the shards
    of a stage, so the closest record with enough runs answers: this shard on this node, the stage
    on this node, this shard anywhere, the stage anywhere."""
    shard = shard_of(info["run"])
    runs = [r for r in recorded(state, info["project"]) if r[0] == info["stage"]]
    for same in (lambda r: r[1] == node and r[2] == shard, lambda r: r[1] == node, lambda r: r[2] == shard):
        seconds = [r[3] for r in runs if same(r)]
        if len(seconds) >= ENOUGH:
            return int(statistics.median(seconds[-10:]))
    return int(statistics.median([r[3] for r in runs][-10:])) if runs else None


def matches(pod, node):
    """None when the pod may go to the node, else why not (its selector or its required affinity)."""
    return selector_refuses(pod, node) or affinity_refuses(pod, node)


def selector_refuses(pod, node):
    labels = node["metadata"].get("labels", {})
    for key, value in (pod["spec"].get("nodeSelector") or {}).items():
        if labels.get(key) != value:
            return key, value
    return None


def required_terms(pod):
    required = (((pod["spec"].get("affinity") or {}).get("nodeAffinity") or {})
                .get("requiredDuringSchedulingIgnoredDuringExecution") or {})
    return required.get("nodeSelectorTerms") or []


def affinity_refuses(pod, node):
    labels, terms = node["metadata"].get("labels", {}), required_terms(pod)
    if terms and not any(all(holds(e, labels) for e in t.get("matchExpressions", [])) for t in terms):
        e = next((e for e in terms[0].get("matchExpressions", []) if not holds(e, labels)), {"key": "?", "values": []})
        return e["key"], ("not " if e.get("operator") == "NotIn" else "") + ",".join(e.get("values", []))
    return None


def holds(expression, labels):
    """One matchExpression of a node selector term, as the scheduler reads it."""
    key, values, op = expression.get("key"), expression.get("values", []), expression.get("operator")
    if op == "In":
        return labels.get(key) in values
    if op == "NotIn":
        return labels.get(key) not in values
    if op == "Exists":
        return key in labels
    if op == "DoesNotExist":
        return key not in labels
    return True  # Gt, Lt: not used by the facilitator; never ruled out on a guess


def never_reason(pod, node, need, alloc):
    if matches(pod, node):
        role = node["metadata"].get("labels", {}).get(f"{LABEL}/role")
        if role == "primary" and required_terms(pod) and not affinity_refuses(pod, node):
            # The job was made with the primary among its nodes (test.sh, affinity), so the primary
            # is open to it: what keeps it off is the stage's own label, not the operator's setting.
            key, value = selector_refuses(pod, node)
            return f"the stage's node_label keeps it to {key}={value}"
        if role == "primary":
            own_docker = any((c.get("securityContext") or {}).get("privileged") for c in running_containers(pod))
            if own_docker:
                return "the primary takes no run that starts its own Docker daemon (primary_privileged_jobs = 0 on the primary)"
            return "the primary is closed to this run"
        key, value = matches(pod, node)
        return f"not one of this run's nodes ({key}={value})"
    if alloc[0] < need[0] or alloc[1] < need[1]:
        return (f"too small: {alloc[0] / 1000:g} CPU / {alloc[1] / 1024:.1f}Gi for runs, "
                f"the run asks {need[0] / 1000:g} CPU / {need[1] / 1024:.1f}Gi")
    return None


def minutes(seconds):
    if seconds is None:
        return "unknown"
    m = max(1, round(seconds / 60))
    return f"{m} min" if m < 90 else f"{m / 60:.1f} h"


def estimate(nodes_doc, pods_doc, state, now):
    nodes = {}
    # Every node that takes runs, off or out of scheduling included: a run that none of them can
    # ever take is impossible; one that only a node off for maintenance could take is not.
    every = {}
    for n in nodes_doc["items"]:
        labels = n["metadata"].get("labels", {})
        if labels.get(f"{LABEL}/role") not in ("test", "primary"):
            continue
        a = n["status"]["allocatable"]
        every[n["metadata"]["name"]] = (n, (cpu_m(a["cpu"]), mem_mi(a["memory"])))
        if out_of_service(n):
            continue
        nodes[n["metadata"]["name"]] = {"doc": n, "alloc": (cpu_m(a["cpu"]), mem_mi(a["memory"]), count(a[SLOTS]) if SLOTS in a else INF),
                                        "occupants": []}

    waiting = []
    for p in pods_doc["items"]:
        phase = p["status"].get("phase")
        if phase in ("Succeeded", "Failed"):
            continue
        labels = p["metadata"].get("labels", {})
        info = {"run": labels.get(f"{LABEL}/run") or p["metadata"]["name"], "project": labels.get(f"{LABEL}/project", ""),
                "stage": labels.get(f"{LABEL}/stage", ""), "part": labels.get(f"{LABEL}/part", ""),
                "from": (p["metadata"].get("annotations") or {}).get(f"{LABEL}/client") or None,
                "session": (p["metadata"].get("annotations") or {}).get(f"{LABEL}/session") or None,
                "branch": (p["metadata"].get("annotations") or {}).get(f"{LABEL}/branch") or None,
                "class": re.sub(r"-[0-9]+$", "", (p["spec"].get("priorityClassName") or "").replace(f"{LABEL}-", "")) or None,
                "need": requests(p), "pod": p, "priority": p["spec"].get("priority") or 0,
                "created": when(p["metadata"]["creationTimestamp"])}
        node = p["spec"].get("nodeName")
        if node:
            if node not in nodes:
                continue
            usual = usual_seconds(state, info, node) if info["part"] == "run" else None
            started = when(p["status"].get("startTime") or p["metadata"]["creationTimestamp"])
            end = INF if usual is None else max(started + usual, now + SOON)
            nodes[node]["occupants"].append({**info, "start": started, "end": end, "usual": usual,
                                             "overdue": usual is not None and started + usual < now})
        elif phase == "Pending" and info["part"] in ("run", "stack"):
            waiting.append(info)

    waiting.sort(key=lambda w: (-w["priority"], w["created"]))
    answers = []
    for place, w in enumerate(waiting, 1):
        never, best = [], None
        for name, n in sorted(nodes.items()):
            why = never_reason(w["pod"], n["doc"], w["need"], n["alloc"])
            if why:
                never.append({"node": name, "why": why})
                continue
            # The first moment the node has room: now, or when enough of what holds it has ended.
            for t in sorted({now} | {o["end"] for o in n["occupants"] if o["end"] < INF}):
                held = [o for o in n["occupants"] if o["end"] > t]
                if all(n["alloc"][i] - sum(o["need"][i] for o in held) >= w["need"][i] for i in range(3)):
                    if best is None or t < best[0]:
                        best = (t, name)
                    break
        # Nodes that could take it and are off or out of scheduling: often all that it waits for.
        held_back = [{"node": name, "why": out_of_service(d)} for name, (d, al) in sorted(every.items())
                     if out_of_service(d) and not never_reason(w["pod"], d, w["need"], al)]
        answer = {"run": w["run"], "project": w["project"], "stage": w["stage"], "from": w["from"], "session": w["session"],
                  "branch": w["branch"], "priority": w["class"], "position": place, "of": len(waiting),
                  "waiting_s": int(now - w["created"]), "cpu_m": w["need"][0], "memory_mb": w["need"][1],
                  "never_on": never, "held_back": held_back, "behind": [], "expected_node": None, "expected_in_s": None,
                  "impossible": bool(every) and all(never_reason(w["pod"], d, w["need"], al) for d, al in every.values())}
        if best:
            t, name = best
            usual = usual_seconds(state, w, name) if w["part"] == "run" else None
            answer["expected_node"], answer["expected_in_s"] = name, int(t - now)
            # Room in CPUs and memory now, and only the node's limit on runs with their own Docker
            # daemon in the way: say so, as that is the operator's setting, not the node's size.
            held = [o for o in nodes[name]["occupants"] if o["end"] > now]
            n = nodes[name]
            if t > now and all(n["alloc"][i] - sum(o["need"][i] for o in held) >= w["need"][i] for i in range(2)):
                answer["held_by"] = f"the node takes {n['alloc'][2]} run(s) with their own Docker daemon at once (docker_runs_per_node)"
            answer["behind"] = [{"run": o["run"], "project": o["project"], "stage": o["stage"], "node": name,
                                 "running_s": int(now - o["start"]) if o["start"] <= now else None,
                                 "left_s": int(o["end"] - now), "overdue": o["overdue"],
                                 "queued_ahead": o["start"] > now}
                                for o in nodes[name]["occupants"] if now < o["end"] <= t]
            nodes[name]["occupants"].append({**w, "start": t, "end": t + usual if usual else INF, "usual": usual, "overdue": False})
        else:
            # No node has room at any time it can foresee: say what holds the nodes it may use.
            answer["behind"] = [{"run": o["run"], "project": o["project"], "stage": o["stage"], "node": name,
                                 "running_s": int(now - o["start"]) if o["start"] <= now else None,
                                 "left_s": None, "overdue": False, "queued_ahead": o["start"] > now}
                                for name, n in sorted(nodes.items()) if name not in {x["node"] for x in never}
                                for o in n["occupants"] if o["part"] in ("run", "stack")]
        answers.append(answer)
    return answers


def starter(a):
    """Who started a waiting run, as far as it was recorded."""
    said = [f"{name} {a[key]}" for name, key in (("from", "from"), ("branch", "branch"), ("session", "session"), ("priority", "priority")) if a.get(key)]
    return "; " + ", ".join(said) if said else ""


def words(a, project=None):
    """One waiting run in plain words."""
    other = lambda b: b["run"] if not project or b["project"] == project else f"a run of another project ({b['stage']})"
    parts = [f"place {a['position']} of {a['of']}"]
    if a.get("impossible"):
        parts = ["can never start: no node of the cluster can ever take it (cancel it, or give the stage a smaller size)"] + parts
    if a["expected_node"] is None and not a["behind"] and a["held_back"]:
        parts.append("no node in service can take it")
    elif a["expected_node"] is None:
        held = ", ".join(f"{other(b)} on {b['node']}" for b in a["behind"]) or "nothing the cluster reports"
        parts.append(f"no node it may use is expected to have room; they hold: {held}")
    elif a["expected_in_s"] == 0:
        parts.append(f"{a['expected_node']} has room now: it should start in a moment")
    else:
        behind = []
        for b in a["behind"]:
            if b["queued_ahead"]:
                behind.append(f"{other(b)} (waiting ahead of it)")
            elif b["overdue"]:
                behind.append(f"{other(b)} on {b['node']} (running {minutes(b['running_s'])}, past its usual time)")
            else:
                behind.append(f"{other(b)} on {b['node']} (running {minutes(b['running_s'])}, about {minutes(b['left_s'])} left)")
        parts.append("behind " + ", ".join(behind))
        parts.append(f"expected on {a['expected_node']} in about {minutes(a['expected_in_s'])}")
        if a.get("held_by"):
            parts.append(a["held_by"])
    if a["held_back"]:
        parts.append(", ".join(f"{n['node']} ({n['why']})" for n in a["held_back"])
                     + " could take it: on the primary, make node-resume NODE=<name> once the machine is on")
    if a["never_on"]:
        parts.append("never on " + "; ".join(f"{n['node']}: {n['why']}" for n in a["never_on"]))
    return "; ".join(parts)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--state")
    ap.add_argument("--capacity", metavar="ROLES")
    ap.add_argument("--reserved", action="store_true")
    ap.add_argument("--kubeconfig")
    ap.add_argument("--project")
    ap.add_argument("--run")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--line", action="store_true")
    o = ap.parse_args()
    if o.capacity:
        nodes = load("PRIMARY_FACILITATOR_NODES_JSON", o.kubeconfig, "get", "nodes")
        pods = load("PRIMARY_FACILITATOR_PODS_JSON", o.kubeconfig, "get", "pods", "-A",
                    "--field-selector=status.phase!=Succeeded,status.phase!=Failed")
        for line in capacity(nodes, pods, o.capacity.split(","), o.reserved):
            print(line)
        return 0
    if not o.state:
        ap.error("--state is needed, except with --capacity")
    now = float(os.environ.get("PRIMARY_FACILITATOR_NOW") or datetime.datetime.now(datetime.timezone.utc).timestamp())
    nodes = load("PRIMARY_FACILITATOR_NODES_JSON", o.kubeconfig, "get", "nodes")
    pods = load("PRIMARY_FACILITATOR_PODS_JSON", o.kubeconfig, "get", "pods", "-A")
    answers = estimate(nodes, pods, o.state, now)
    total = len(answers)
    if o.run:
        answers = [a for a in answers if a["run"] == o.run]
    elif o.project:
        answers = [a for a in answers if a["project"] == o.project]
    if o.line:
        if answers:
            print(words(answers[0], o.project))
        return 0
    if o.json:
        json.dump({"waiting": total, "runs": answers}, sys.stdout, indent=2)
        print()
        return 0
    if not answers:
        print(f"no run of {o.project} waits" if o.project else "no run waits", f"({total} waiting in all)")
        return 0
    for a in answers:
        print(f"{a['run']}  {a['stage']}  {a['cpu_m'] / 1000:g} CPU / {a['memory_mb'] / 1024:.1f}Gi, waiting {minutes(a['waiting_s'])}{starter(a)}")
        print(f"  {words(a, o.project)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
