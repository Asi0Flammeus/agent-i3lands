# agent-i3lands — Historical handoff (superseded)

This file is kept as project history, not as the current implementation plan.

## Status

The work described in the original handoff has been substantially shipped and the repo has moved on.

Current supported surfaces are:
- `i3blocks-agents` for the bar badge
- the optional `eww` pill widget in `config/eww/`
- `i3lands view --watch` as the textual live surface
- `i3lands-toggle` as the canonical human entrypoint

The old Rofi/picker direction from the original handoff is no longer current:
- `config/i3lands.rasi` has been removed
- `i3lands pick` is not a supported surface
- click/keybind flows should route through `i3lands-toggle` or `i3lands view --watch`

## What shipped from that handoff

- Claude hooks now write richer live-state metadata into the shared queue
- PI hooks publish compatible live-state fields (`tool`, `tool_summary`, `focus`, `progress`, `error`)
- `i3lands list --json`, `status --json`, and `view` consume the unified schema
- the eww pill/feed became the primary floating UI
- smoke coverage now includes supported-surface regressions

## Durable architectural rules

If this repo evolves further, these are the parts worth preserving:

1. The JSONL queue is the control-plane source of truth.
2. Sidecars are compatibility/runtime helpers, not the primary data model.
3. Claude and PI do not have identical runtime fidelity.
   - PI can stream tool progress.
   - Claude should expose only the discrete state its hooks actually provide.
4. UI surfaces should reflect the real queue contract instead of inventing parallel state.
5. Prefer one canonical entrypoint per surface. Right now that entrypoint is `i3lands-toggle`.

## Current validation commands

```sh
bash -n bin/* lib/* test/smoke.sh
bash test/smoke.sh
```

## Source of truth

For current behavior and wiring, prefer:
- `README.md`
- `test/smoke.sh`
- `bin/i3lands`
- `bin/i3blocks-agents`
- `bin/i3lands-toggle`
- `config/eww/README.md`
