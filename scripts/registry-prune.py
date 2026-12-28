#!/usr/bin/env python3
"""Remove a project's per-commit image tags from the cluster registry once the commit is old.

Called by `make image-prune-commits` (scripts/image.sh). Standard library only.

A stage that builds a commit's images pushes them as
<registry>/primary-facilitator/<project>/<image>:<full commit sha>. Those tags grow by one per
commit and image. This removes a tag whose commit was made more than KEEP_DAYS ago, read from the
git repositories given (the project's checkout and the commits clients sent). A tag that is not a
full commit sha is never touched (images put there with `make image-mirror`). A commit found in
none of the repositories is kept unless --remove-unknown. A manifest that a kept tag also points
at is never deleted, since deleting it would take the kept tag with it.

Deleting a tag frees no disk by itself; the registry's garbage collection does that
(scripts/image.sh runs it with GC=1).

  registry-prune.py --url URL --project NAME --keep-days N [--repo DIR …] [--remove-unknown] [--dry-run]
"""
import argparse
import json
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ACCEPT = ", ".join([
    "application/vnd.docker.distribution.manifest.v2+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
    "application/vnd.oci.image.manifest.v1+json",
    "application/vnd.oci.image.index.v1+json",
])
SHA = re.compile(r"^[0-9a-f]{40}$")


def request(url, method="GET"):
    req = urllib.request.Request(url, method=method, headers={"Accept": ACCEPT})
    with urllib.request.urlopen(req, timeout=15) as response:
        return response.headers, response.read()


def catalog(base):
    """Every repository of the registry, page by page: it refuses a page above its own limit
    (1000 unless configured) with a 400, and names the next page in a Link header."""
    repos, url = [], f"{base}/v2/_catalog?n=100"
    while url:
        headers, body = request(url)
        repos += json.loads(body).get("repositories") or []
        following = re.match(r'\s*<([^>]+)>\s*;\s*rel="?next"?', headers.get("Link") or "")
        url = urllib.parse.urljoin(url, following[1]) if following else None
    return repos


def commit_time(repos, sha):
    for repo in repos:
        out = subprocess.run(["git", "-C", repo, "log", "-1", "--format=%ct", sha, "--"],
                             capture_output=True, text=True)
        if out.returncode == 0 and out.stdout.strip():
            return int(out.stdout.strip())
    return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--url", required=True)
    parser.add_argument("--project", required=True)
    parser.add_argument("--keep-days", type=float, required=True)
    parser.add_argument("--repo", action="append", default=[])
    parser.add_argument("--remove-unknown", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    base = args.url.rstrip("/")
    prefix = f"primary-facilitator/{args.project}/"
    cutoff = time.time() - args.keep_days * 86400

    try:
        repos = [r for r in catalog(base) if r.startswith(prefix)]
    except urllib.error.HTTPError as error:
        print(f"the cluster registry at {base} refused to list its repositories: {error}", file=sys.stderr)
        return 1
    except (urllib.error.URLError, OSError) as error:
        print(f"the cluster registry is not answering at {base}: {error}", file=sys.stderr)
        return 1

    removed = kept = unknown = 0
    for repo in sorted(repos):
        _, body = request(f"{base}/v2/{repo}/tags/list")
        tags = json.loads(body).get("tags") or []
        digests = {}
        for tag in tags:
            headers, _ = request(f"{base}/v2/{repo}/manifests/{tag}", method="HEAD")
            digests[tag] = headers.get("Docker-Content-Digest", "")
        old = []
        for tag in tags:
            if not SHA.match(tag):
                continue
            when = commit_time(args.repo, tag)
            if when is None:
                unknown += 1
                if not args.remove_unknown:
                    continue
            elif when >= cutoff:
                continue
            old.append(tag)
        staying = {digests[t] for t in tags if t not in old}
        for tag in old:
            digest = digests[tag]
            if not digest or digest in staying:
                kept += 1
                print(f"kept {repo}:{tag[:12]} (its image is also tagged with a newer commit or a name)")
                continue
            if args.dry_run:
                print(f"would remove {repo}:{tag[:12]}")
            else:
                request(f"{base}/v2/{repo}/manifests/{digest}", method="DELETE")
                print(f"removed {repo}:{tag[:12]}")
            staying.add(digest)  # one delete per manifest, however many old tags share it
            removed += 1
    verb = "would remove" if args.dry_run else "removed"
    print(f"{args.project}: {verb} {removed} commit tag(s) older than {args.keep_days:g} day(s); "
          f"{unknown} of a commit not found here" + ("" if args.remove_unknown else " kept (REMOVE_UNKNOWN=1 removes them)"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
