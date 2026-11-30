<!-- Copy into your project's agent guidance (for example its CLAUDE.md or AGENTS.md). -->

## Verification may run on a cluster

This project can run its verification stages on a primary-facilitator cluster when one is
installed on this machine. **You do not choose where a stage runs.** Run the project's ordinary
verify command; it decides, and it prints one line starting with `[primary-facilitator]` saying where
the stage ran and why.

- **The verdict is the same wherever it ran.** Read the exit code and the log as you always do.
- **`[primary-facilitator] … running locally (…)` is normal**, not a problem to fix: no facilitator is
  installed, its cluster is off, or this project is not set up for it.
- **Exit codes 90 to 93 are the cluster's, never the code's.** Do not change code because of
  them. Under the default setting the stage is re-run locally by itself.
- **Do not call `primary-facilitator`, `kubectl` or `docker` to work around a failed run**, and do not edit
  `.primary-facilitator/project.conf` to make a stage pass. That file describes the stages; changing it
  is a change to how this project is verified and is reviewed like one.
- **To see what is free** before starting several verifications at once: `primary-facilitator capacity`. When it
  says a stage "would queue", starting more runs of it gains nothing.
