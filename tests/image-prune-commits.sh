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
import http.server, json, sys, urllib.parse
tags = {"primary-facilitator/another-project/api": {"$OLD": "sha256:f"},
        "primary-facilitator/example-project/api": {"$OLD": "sha256:a", "$SHARED": "sha256:b", "$NEW": "sha256:b", "$UNKNOWN": "sha256:c", "latest": "sha256:d"},
        "primary-facilitator/other-project/api": {"$OLD": "sha256:e"}}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, body=b"", headers=()):
        self.send_response(200 if self.command != "DELETE" else 202)
        for k, v in headers: self.send_header(k, v)
        self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        if self.path.startswith("/v2/_catalog"):
            # As the real one: a page above 1000 is refused, and a Link names the next. One name a page.
            q = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(self.path).query))
            if int(q.get("n", 100)) > 1000: return self.send_error(400)
            left = [r for r in sorted(tags) if r > q.get("last", "")]
            link = [("Link", '</v2/_catalog?last=%s&n=1>; rel="next"' % urllib.parse.quote(left[0], safe=""))] if left[1:] else []
            return self.send(json.dumps({"repositories": left[:1]}).encode(), link)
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
grep -q 'sha256:c\|sha256:d\|sha256:e\|sha256:f' "$DELETED" && fail "an unknown commit, a named tag or another project's tag was deleted"
ok "a commit not found here, a named tag and another project's tags stay"
grep -q '1 of a commit not found here kept' "$OUT" || fail "the unknown commit is not counted"
: >"$DELETED"
expect 0 "removed primary-facilitator/example-project/api:${UNKNOWN:0:12}" 'REMOVE_UNKNOWN=1 removes a commit not found here' make -s image-prune-commits REMOVE_UNKNOWN=1
expect 0 "removed 0 commit tag" 'a long KEEP_DAYS removes nothing' make -s image-prune-commits KEEP_DAYS=100000
expect fail 'must be a number of days' 'KEEP_DAYS must be a number' make -s image-prune-commits KEEP_DAYS=week
expect 0 'registry garbage-collect' 'GC=1 with DRY_RUN prints the garbage collection' make -s image-prune-commits DRY_RUN=1 GC=1

# image-mirror writes down what it mirrored, and AGAIN=1 puts it all back after the cluster was
# formed again (cluster-destroy removes the registry's data). docker and curl are fakes here:
# docker knows two images and writes down what it is asked; the registry answers.
FB=$PRIMARY_FACILITATOR_LOCAL_DIR/fake-bin DC=$PRIMARY_FACILITATOR_LOCAL_DIR/docker-calls
mkdir -p "$FB"
printf '#!/bin/sh\nexit 0\n' >"$FB/curl"
cat >"$FB/docker" <<F
#!/bin/sh
echo "\$*" >>"$DC"
case "\$*" in
  "image inspect lab-base:1"|"image inspect lab-db:2") exit 0 ;;
  "image inspect "*) exit 1 ;;
esac
exit 0
F
chmod +x "$FB/curl" "$FB/docker"
expect 0 'mirrored lab-base:1' 'image-mirror pushes an image of this machine' env PATH="$FB:$PATH" make -s image-mirror IMAGE=lab-base:1 AS=base:1
env PATH="$FB:$PATH" make -s image-mirror IMAGE=lab-db:2 AS=db:2 >"$OUT" 2>&1 || fail "the second mirror failed: $(cat "$OUT")"
env PATH="$FB:$PATH" make -s image-mirror IMAGE=lab-base:1 AS=base:1 >"$OUT" 2>&1 || fail "mirroring again failed: $(cat "$OUT")"
M=$PRIMARY_FACILITATOR_LOCAL_DIR/state/mirrors/example-project
[ "$(cat "$M")" = "$(printf 'db:2 lab-db:2\nbase:1 lab-base:1')" ] || fail "what was mirrored is not written down once each: $(cat "$M")"
ok 'and writes down each image it mirrored, once'
: >"$DC"
expect 0 'push localhost:.*/primary-facilitator/example-project/db:2' 'AGAIN=1 with DRY_RUN plans every image written down' env PATH="$FB:$PATH" make -s image-mirror AGAIN=1 DRY_RUN=1
[ ! -s "$DC" ] || fail "DRY_RUN called docker: $(cat "$DC")"
expect 0 'mirrored lab-base:1' 'AGAIN=1 puts every image written down back' env PATH="$FB:$PATH" make -s image-mirror AGAIN=1
grep -q 'push -q localhost:.*/primary-facilitator/example-project/db:2' "$DC" && grep -q 'push -q localhost:.*/primary-facilitator/example-project/base:1' "$DC" || fail "AGAIN=1 did not push both: $(cat "$DC")"
printf 'gone:3 lab-gone:3\n' >>"$M"
expect fail 'not on this machine any more: lab-gone:3' 'AGAIN=1 names an image no longer on this machine, and fails' env PATH="$FB:$PATH" make -s image-mirror AGAIN=1
expect 0 'sudo rm -rf /var/lib/primary-facilitator' 'cluster-destroy with DRY_RUN says it removes the registry and how to put its images back' make -s cluster-destroy DRY_RUN=1
grep -q 'image-mirror AGAIN=1' "$OUT" || fail "cluster-destroy did not say how to put the mirrored images back"
