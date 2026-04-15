# agent-i3lands

Dynamic Island for Linux/i3 + tmux + Claude Code. Open-source take on [Vibe Island](https://vibeisland.app).

Monitor Claude Code agents running in tmux panes, get clickable notifications when they finish or need attention, jump directly to the right pane with one click.

See [`plan.md`](./plan.md) for the Phase 1 implementation plan.

## Status

Phase 1 — design locked, implementation pending. Run `/orchestrate-team` with `plan.md` as the brief.

## Stack

Bash · jq · tmux · dunst · fzf · i3blocks. Zero compile step.
