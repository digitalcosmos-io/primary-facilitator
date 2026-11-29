# Control node (phase 1)

Not implemented yet. The `fleet` CLI and the dispatcher that run on the operator's machine and
drive every node over SSH + tmux.

```
fleet               entry point: check | doctor | status | start | stop | send | attach | logs | drain
lib/                ssh transport, tmux session handling, inventory and profile loading
dispatcher/         lanes, roles and item assignment
```

Build order and open decisions: `docs/roadmap.md` → Phase 1.
