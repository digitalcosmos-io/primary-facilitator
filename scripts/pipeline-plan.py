#!/usr/bin/env python3
"""Divide a project's test stack among the nodes of the cluster, with the operator.

Reads the nodes (name, allocatable millicpu, allocatable Mi), the services the project declares
(name, millicpu, Mi, the service it must share a node with) and what other pipelines already
hold. Proposes a division, lets the operator move services, and prints the accepted one as
`place <service> <node>` lines. Standard library only.

The proposal puts the largest service first, each on the node that keeps the most memory free
afterwards: the load ends up level across unequal machines, and no node is filled to the point
where it swaps.
"""
import argparse
import sys


def rows(path, n):
    out = []
    with open(path) as fh:
        for line in fh:
            parts = line.split()
            if parts:
                out.append(parts + [""] * (n - len(parts)))
    return out


class Plan:
    def __init__(self, nodes, services, taken, scores=(), prefers=()):
        # scores: node -> {"cpu": one-core score, "disk": sync-write IOPS}, from make node-benchmark.
        self.scores = {r[0]: {"cpu": int(r[1] or 0), "disk": int(r[2] or 0)} for r in scores}
        self.prefers = {r[0]: r[1] for r in prefers if r[1] in ("cpu", "disk")}
        self.nodes = {n[0]: [int(n[1]), int(n[2])] for n in nodes}
        for name, cpu, mem in taken:
            if name in self.nodes:
                self.nodes[name][0] -= int(cpu)
                self.nodes[name][1] -= int(mem)
        self.services = {s[0]: (int(s[1]), int(s[2])) for s in services}
        self.partner = {s[0]: s[3] for s in services if s[3]}
        self.place = {}

    def group(self, name):
        """The services that must sit on one node together with `name`."""
        root = name
        seen = set()
        while root in self.partner and root not in seen:
            seen.add(root)
            root = self.partner[root]
        return sorted(s for s in self.services if self._root(s) == root)

    def _root(self, name):
        seen = set()
        while name in self.partner and name not in seen:
            seen.add(name)
            name = self.partner[name]
        return name

    def left(self, node, without=()):
        cpu, mem = self.nodes[node]
        for s, n in self.place.items():
            if n == node and s not in without:
                cpu -= self.services[s][0]
                mem -= self.services[s][1]
        return cpu, mem

    def need(self, names):
        return sum(self.services[s][0] for s in names), sum(self.services[s][1] for s in names)

    def fits(self, names, node):
        cpu, mem = self.left(node, without=names)
        need_cpu, need_mem = self.need(names)
        return need_cpu <= cpu and need_mem <= mem

    def propose(self):
        self.place = {}
        groups = {tuple(self.group(s)) for s in self.services}
        for names in sorted(groups, key=lambda g: (-self.need(g)[1], g)):
            best = [n for n in self.nodes if self.fits(names, n)]
            if not best:
                continue
            # A group that says what it is hungry for goes to the fitting node measured fastest at
            # that; without a measurement, or without a preference, to the node left with most memory.
            kind = next((self.prefers[s] for s in names if s in self.prefers), None)
            node = max(best, key=lambda n: (self.scores.get(n, {}).get(kind, 0) if kind else 0,
                                            self.left(n)[1] - self.need(names)[1], n))
            for s in names:
                self.place[s] = node

    def unplaced(self):
        return sorted(s for s in self.services if s not in self.place)

    def move(self, name, node):
        if name not in self.services:
            return f"no service '{name}'"
        if node not in self.nodes:
            return f"no node '{node}'"
        names = self.group(name)
        if not self.fits(names, node):
            cpu, mem = self.left(node, without=names)
            need_cpu, need_mem = self.need(names)
            return (f"{' + '.join(names)} needs {need_cpu / 1000:g} CPU and {need_mem} Mi; "
                    f"{node} has {cpu / 1000:g} CPU and {mem} Mi left")
        for s in names:
            self.place[s] = node
        return None

    def show(self, out):
        print(f"{'NODE':<16} {'CPU used/all':>13} {'MEMORY used/all':>18} {'LEFT':>20}  SERVICES", file=out)
        for node in sorted(self.nodes):
            cpu, mem = self.nodes[node]
            lcpu, lmem = self.left(node)
            here = sorted(s for s, n in self.place.items() if n == node)
            used = f"{(cpu - lcpu) / 1000:.1f}/{cpu / 1000:.1f}"
            held = f"{(mem - lmem) / 1024:.1f}/{mem / 1024:.1f} Gi"
            free = f"{lcpu / 1000:.1f} CPU {lmem / 1024:.1f} Gi"
            mark = self.scores.get(node)
            speed = f"  [core {mark['cpu']}, disk {mark['disk']}]" if mark else ""
            print(f"{node:<16} {used:>13} {held:>18} {free:>20}  {' '.join(here) or '-'}{speed}", file=out)
        for s in self.unplaced():
            cpu, mem = self.services[s]
            print(f"NOT PLACED: {s} ({cpu / 1000:g} CPU, {mem} Mi) fits on no node as things stand", file=out)
        lcpu = sum(self.left(n)[0] for n in self.nodes)
        lmem = sum(self.left(n)[1] for n in self.nodes)
        print(f"left for test runners: {lcpu / 1000:.1f} CPU, {lmem / 1024:.1f} Gi across {len(self.nodes)} node(s)", file=out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--nodes", required=True)
    ap.add_argument("--services", required=True)
    ap.add_argument("--taken", required=True)
    ap.add_argument("--scores", help="node, one-core score, sync-write IOPS")
    ap.add_argument("--prefers", help="service, cpu|disk")
    ap.add_argument("--keep", help="an earlier division to start from")
    ap.add_argument("--accept", action="store_true")
    args = ap.parse_args()
    plan = Plan(rows(args.nodes, 3), rows(args.services, 4), rows(args.taken, 3),
                rows(args.scores, 3) if args.scores else (), rows(args.prefers, 2) if args.prefers else ())
    if not plan.nodes:
        sys.exit("no test node to divide the stack among")
    if not plan.services:
        sys.exit("the profile declares no service.<name>.cpus / .memory")
    plan.propose()
    if args.keep:
        for name, node, *_ in rows(args.keep, 2):
            if name in plan.services and node in plan.nodes:
                plan.move(name, node)
    err = sys.stderr
    plan.show(err)
    while not args.accept:
        print("\na = accept   m <service> <node> = move   p = propose again   q = quit without saving", file=err)
        print("> ", end="", file=err, flush=True)
        line = sys.stdin.readline()
        words = line.split()
        if not line or words[:1] == ["q"]:
            sys.exit("nothing saved")
        if words[:1] == ["a"]:
            break
        if words[:1] == ["p"]:
            plan.propose()
        elif words[:1] == ["m"] and len(words) == 3:
            problem = plan.move(words[1], words[2])
            if problem:
                print(f"refused: {problem}", file=err)
                continue
        else:
            print("not understood", file=err)
            continue
        plan.show(err)
    if plan.unplaced():
        sys.exit("not saved: " + ", ".join(plan.unplaced()) + " could not be placed. Make a service smaller in the "
                 "profile, move others to make room, or add a machine")
    for s in sorted(plan.place):
        print(f"place {s} {plan.place[s]}")
    lcpu = sum(plan.left(n)[0] for n in plan.nodes)
    lmem = sum(plan.left(n)[1] for n in plan.nodes)
    print(f"runners {lcpu} {lmem}")


if __name__ == "__main__":
    main()
