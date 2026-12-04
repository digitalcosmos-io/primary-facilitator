#!/usr/bin/env bash
# Test of image-prune-commits against a small fake registry (a Python HTTP server). No Docker.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
CO=$PRIMARY_FACILITATOR_LOCAL_DIR/checkout
mkdir -p "$CO"
git -C "$CO" init -q -b main
git -C "$CO" remote add origin https://example.invalid/example-org/example-project.git
GIT_COMMITTER_DATE='2020-01-01T00:00:00Z' git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m old
OLD=$(git -C "$CO" rev-parse HEAD)
GIT_COMMITTER_DATE='2020-01-02T00:00:00Z' git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m old-shared
SHARED=$(git -C "$CO" rev-parse HEAD)
git -C "$CO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m new
NEW=$(git -C "$CO" rev-parse HEAD)
UNKNOWN=0123456789abcdef0123456789abcdef01234567
make -s project-add NAME=example-project CHECKOUT="$CO" >/dev/null

# The registry: one repository of the project, one of another project. SHARED's image is also NEW's.
DELETED=$PRIMARY_FACILITATOR_LOCAL_DIR/deleted
cat >"$PRIMARY_FACILITATOR_LOCAL_DIR/registry.py" <<PY
import http.server, json, sys
tags = {"primary-facilitator/example-project/api": {"$OLD": "sha256:a", "$SHARED": "sha256:b", "$NEW": "sha256:b", "$UNKNOWN": "sha256:c", "latest": "sha256:d"},
        "primary-facilitator/other-project/api": {"$OLD": "sha256:e"}}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, body=b"", headers=()):
        self.send_response(200 if self.command != "DELETE" else 202)
        for k, v in headers: self.send_header(k, v)
        self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        if self.path.startswith("/v2/_catalog"): return self.send(json.dumps({"repositories": sorted(tags)}).encode())
        repo = self.path[4:].rsplit("/tags/list", 1)[0]
        self.send(json.dumps({"name": repo, "tags": sorted(tags[repo])}).encode())
    def do_HEAD(self):
        repo, tag = self.path[4:].split("/manifests/")
        self.send(headers=[("Docker-Content-Digest", tags[repo][tag])])
    def do_DELETE(self):
        open("$DELETED", "a").write(self.path + "\n"); self.send()
s = http.server.HTTPServer(("127.0.0.1", 0), H)
print(s.server_port, flush=True)
s.serve_forever()
PY
python3 "$PRIMARY_FACILITATOR_LOCAL_DIR/registry.py" >"$PRIMARY_FACILITATOR_LOCAL_DIR/port" &
SERVER=$!
trap 'kill $SERVER 2>/dev/null || true; rm -rf "$PRIMARY_FACILITATOR_LOCAL_DIR"' EXIT
i=0; until [ -s "$PRIMARY_FACILITATOR_LOCAL_DIR/port" ] || [ "$i" -ge 50 ]; do i=$((i + 1)); sleep 0.1; done
PRIMARY_FACILITATOR_REGISTRY_URL=http://127.0.0.1:$(cat "$PRIMARY_FACILITATOR_LOCAL_DIR/port")
export PRIMARY_FACILITATOR_REGISTRY_URL

expect 0 "would remove primary-facilitator/example-project/api:${OLD:0:12}" 'DRY_RUN names the tag of an old commit' make -s image-prune-commits DRY_RUN=1
[ ! -e "$DELETED" ] || fail "DRY_RUN deleted something"
ok 'and deletes nothing'
expect 0 "removed primary-facilitator/example-project/api:${OLD:0:12}" 'the tag of a commit older than KEEP_DAYS is removed' make -s image-prune-commits
grep -qx '/v2/primary-facilitator/example-project/api/manifests/sha256:a' "$DELETED" || fail "the old manifest was not deleted by its digest"
grep -q 'sha256:b' "$DELETED" && fail "an image a newer commit is also tagged with was deleted"
grep -q "kept primary-facilitator/example-project/api:${SHARED:0:12}" "$OUT" || fail "the shared image was not said to be kept"
ok 'an image also tagged with a newer commit stays'
grep -q 'sha256:c\|sha256:d\|sha256:e' "$DELETED" && fail "an unknown commit, a named tag or another project's tag was deleted"
ok "a commit not found here, a named tag and another project's tags stay"
grep -q '1 of a commit not found here kept' "$OUT" || fail "the unknown commit is not counted"
: >"$DELETED"
expect 0 "removed primary-facilitator/example-project/api:${UNKNOWN:0:12}" 'REMOVE_UNKNOWN=1 removes a commit not found here' make -s image-prune-commits REMOVE_UNKNOWN=1
expect 0 "removed 0 commit tag" 'a long KEEP_DAYS removes nothing' make -s image-prune-commits KEEP_DAYS=100000
expect fail 'must be a number of days' 'KEEP_DAYS must be a number' make -s image-prune-commits KEEP_DAYS=week
expect 0 'registry garbage-collect' 'GC=1 with DRY_RUN prints the garbage collection' make -s image-prune-commits DRY_RUN=1 GC=1
