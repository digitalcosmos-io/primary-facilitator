# Docker runner (phase 2)

Not implemented yet. Replaces a hand-built node with a reproducible container that has a private
inner Docker daemon. Planned contents:

```
Dockerfile            base image: OS, git, agent CLI, code-host CLI
entrypoint.sh         supervisor: bootstrap → preflight → heartbeat loop
compose.yaml          runner + inner Docker daemon, volumes, limits
```

See `docs/earlier-design/architecture.md` → "Later shape" and `docs/roadmap.md` → Phase 2.
