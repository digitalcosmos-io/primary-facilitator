#!/usr/bin/env python3
"""What the cluster did over the last hours, from what the primary recorded (make cluster-report).

Reads config/local/state/benchmarks/<project>/runs.tsv and, for a failed run, its kept log. Read
only; standard library only. The nodes, as `name millicpu memory …` lines, come on standard input:
they turn reserved CPU into a share of what each machine offers.
"""
import argparse
import datetime as dt
import glob
import os
import re
import sys
from collections import Counter, OrderedDict

# A run is `<stage>-<commit>-<random>`, with `-s<n>` for one shard of a run that was cut.
RUN = re.compile(r"-([0-9a-f]{7,40})-[0-9a-z]+(-s\d+)?$")
ESCAPES = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
# What a test runner prints for a failed test, most telling first. Each is tied to the start of a
# line: a suite that tests a runner prints FAIL in the middle of lines that passed.
REASONS = [
    re.compile(r"^\d+\) (\S*(?:::|\\)\S.*)"),       # PHPUnit
    re.compile(r"^FAILED (\S+::.*)"),               # pytest
    re.compile(r"^\s*--- FAIL: (.+)"),              # go test
    re.compile(r"^\s*(?:FAIL|not ok)\b[\s:-]+(.+)"),  # vitest, jest, TAP, shell suites
    re.compile(r"^((?:\w+\.)*\w*(?:Error|Exception): .+)"),
    re.compile(r"^(make(?:\[\d+\])?: \*\*\* .+)"),
]
# The time a suite took is not part of what failed.
TOOK = re.compile(r"\s*\(\d+(\.\d+)?m?s\)$")
SHOWN = 15
WIDTH = 150


def outcome(result):
    """passed, failed, stopped or none (no verdict on the code), from the record's result."""
    if result == "passed":
        return "passed"
    if result in ("stopped", "cancelled"):
        return "stopped"
    # 90 to 99 are this tool's own codes, never a stage's.
    if result in ("no-verdict", "out-of-memory") or re.fullmatch(r"exit-9\d", result):
        return "none"
    return "failed"


class Run:
    def __init__(self, project, f):
        self.project, self.id, self.stage, self.node = project, f[1], f[2], f[4]
        self.ended = dt.datetime.fromisoformat(f[0].replace("Z", "+00:00"))
        self.cpu, self.queued, self.seconds = (int(f[i]) if f[i].isdigit() else 0 for i in (5, 7, 8))
        self.result, self.outcome = f[9], outcome(f[9])
        m = RUN.search(self.id)
        # The same work: this stage, and this shard of it, on this commit.
        self.work = (project, self.stage, m.group(1), m.group(2) or "") if m else None

    def seconds_since(self, start):
        """Its running time inside the window: a run may have started before it."""
        return max(0, min(self.seconds, (self.ended - start).total_seconds()))


def records(state, project):
    runs = []
    for path in sorted(glob.glob(os.path.join(state, "benchmarks", project or "*", "runs.tsv"))):
        name = os.path.basename(os.path.dirname(path))
        with open(path, encoding="utf-8", errors="replace") as lines:
            for line in lines:
                try:
                    runs.append(Run(name, line.rstrip("\n").split("\t")))
                except (IndexError, ValueError):
                    continue  # the header, or a line cut short
    return runs


def quantile(values, q):
    values = sorted(values)
    return values[min(len(values) - 1, int(q * len(values)))] if values else None


def minutes(seconds):
    return "-" if seconds is None else f"{seconds / 60:.1f}m"


def rate(runs):
    """Of the runs that gave a verdict, the share that passed."""
    c = Counter(r.outcome for r in runs)
    judged = c["passed"] + c["failed"]
    return f"{100 * c['passed'] / judged:.1f}%" if judged else "-"


def counts(runs):
    c = Counter(r.outcome for r in runs)
    return [len(runs), c["passed"], c["failed"], c["stopped"], c["none"], rate(runs)]


def table(head, rows):
    rows = [[str(c) for c in row] for row in [head, *rows]]
    wide = [max(len(row[i]) for row in rows) for i in range(len(head))]
    for row in rows:
        print("  ".join(c.ljust(w) if i == 0 else c.rjust(w) for i, (c, w) in enumerate(zip(row, wide))).rstrip())


def reason(state, run):
    """The first failed test its log names, and how many more it names."""
    try:
        with open(os.path.join(state, "runs", run.project, run.id + ".log"), encoding="utf-8", errors="replace") as log:
            found = [[] for _ in REASONS]
            above = None  # the pattern and indent of the line before, when it opened a list of failures
            for line in log:
                line = ESCAPES.sub("", line).rstrip()
                hit = next(((i, m) for i, m in ((i, p.match(line)) for i, p in enumerate(REASONS)) if m), None)
                if not hit:
                    above = None
                    continue
                i, text = hit[0], TOOK.sub("", " ".join(hit[1].group(1).split()))
                indent = len(line) - len(line.lstrip())
                if above and above[0] == i and indent > above[1] and len(found[i]) == 1:
                    # A failure listed under a heading that failed for it: the heading alone would
                    # put different causes together.
                    found[i][0] += ": " + text
                elif text not in found[i]:
                    found[i].append(text)
                above = (i, indent)
    except OSError:
        return "its log is no longer kept", 0
    for texts in found:
        if texts:
            return texts[0], len(texts) - 1
    return "its log names no failed test", 0


def periods(hours):
    """Days for a window of two days or more, else quarters of it; never more than ten lines."""
    n = min(10, round(hours / 24)) if hours >= 48 else 4
    return [(hours * (n - i) / n, hours * (n - i - 1) / n) for i in range(n)]


def failures(state, runs, everything):
    failed = sorted((r for r in runs if r.outcome == "failed"), key=lambda r: r.ended, reverse=True)
    if not failed:
        print("No run failed.")
        return
    passes = {}
    for r in everything:
        if r.outcome == "passed" and r.work:
            passes.setdefault(r.work, r)
    groups = OrderedDict()
    for r in failed:
        text, more = reason(state, r)
        groups.setdefault((r.project, r.stage, text), []).append((r, more))
    flaky = sum(1 for r in failed if r.work in passes)
    print(f"Failures, by what failed first ({len(failed)} runs; {flaky} on a commit that also passed the same stage)")
    ordered = sorted(groups.items(), key=lambda g: -len(g[1]))
    for (_, stage, text), members in ordered[:SHOWN]:
        print(f"\n  {len(members)}x {stage}: {text[:WIDTH]}")
        for r, more in members:
            also = passes.get(r.work)
            print(f"     {r.ended:%m-%d %H:%M}  {r.id}  on {r.node}, {r.result}"
                  + (f", and {more} more" if more else "")
                  + (f"  INTERMITTENT: the same commit passed as {also.id}" if also else ""))
    if len(ordered) > SHOWN:
        print(f"\n  and {len(ordered) - SHOWN} more kinds of failure: ask for fewer HOURS")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--state", required=True)
    p.add_argument("--hours", type=float, default=72)
    p.add_argument("--project", default="")
    a = p.parse_args()
    offers = {}
    for line in sys.stdin:
        f = line.split()
        if len(f) > 1 and f[1].isdigit():
            offers[f[0]] = int(f[1])
    now = dt.datetime.now(dt.timezone.utc)
    start = now - dt.timedelta(hours=a.hours)
    everything = records(a.state, a.project)
    runs = [r for r in everything if start <= r.ended <= now]
    print(f"Runs that ended in the last {a.hours:g} hours, since {start:%Y-%m-%d %H:%M} UTC"
          + (f", of {a.project}" if a.project else ""))
    if not runs:
        print("none recorded")
        return
    head = ["RUNS", "PASSED", "FAILED", "STOPPED", "NO_VERDICT", "PASS_RATE"]
    print()
    rows = []
    for old, new in periods(a.hours):
        part = [r for r in runs if now - dt.timedelta(hours=old) <= r.ended < now - dt.timedelta(hours=new)
                or (new == 0 and r.ended == now)]
        rows.append([f"{old:g} to {new:g} h ago", *counts(part), minutes(quantile([r.queued for r in part], .5))])
    rows.append(["all", *counts(runs), minutes(quantile([r.queued for r in runs], .5))])
    table(["PERIOD", *head, "WAIT"], rows)

    several = len({r.project for r in runs}) > 1
    by = OrderedDict()
    for r in sorted(runs, key=lambda r: (r.project, r.stage)):
        by.setdefault(f"{r.project}/{r.stage}" if several else r.stage, []).append(r)
    total = sum(r.seconds_since(start) for r in runs) or 1
    print()
    table(["STAGE", *head, "TIME", "TIME_90", "WAIT", "WAIT_MAX", "SHARE"],
          [[name, *counts(rs),
            minutes(quantile([r.seconds for r in rs if r.outcome == "passed"], .5)),
            minutes(quantile([r.seconds for r in rs if r.outcome == "passed"], .9)),
            minutes(quantile([r.queued for r in rs], .5)), minutes(max(r.queued for r in rs)),
            f"{100 * sum(r.seconds_since(start) for r in rs) / total:.0f}%"] for name, rs in by.items()])

    print()
    rows = []
    for node in sorted(set(offers) | {r.node for r in runs}):
        rs = [r for r in runs if r.node == node]
        used = sum(r.cpu * r.seconds_since(start) for r in rs)
        share = f"{100 * used / (offers[node] * a.hours * 3600):.0f}%" if offers.get(node) else "-"
        rows.append(["(no node)" if node == "-" else node, *counts(rs),
                     f"{sum(r.seconds_since(start) for r in rs) / 3600:.1f}h", share])
    table(["NODE", *head, "RUN_TIME", "CPU_RESERVED"], rows)
    print()
    print("Each shard of a run counts as one. PASS_RATE: of the runs that passed or failed. TIME: median of those that passed; TIME_90: nine in ten")
    print("took less. WAIT: median. SHARE: of all running time. CPU_RESERVED: of what the node offers now, over the whole window; runs still going")
    print("are not in it. (no node): ended before it had one.")
    print()
    failures(a.state, runs, everything)


if __name__ == "__main__":
    main()
