# agent-i3lands

Dynamic Island for Linux/i3 + tmux + Claude Code and PI Agent. Open-source take on [Vibe Island](https://vibeisland.app).

Monitor Claude Code agents running in tmux panes via a floating eww pill widget (or i3blocks badge), and jump directly to the right pane with one click or keystroke.

Surface policy:
- `i3lands-toggle` is the canonical human entrypoint
- with `eww`, it toggles the pill + expanded list cleanly, with keyboard navigation
- without `eww`, it falls back to `i3lands view --watch`

## Requirements

- **i3wm** + **tmux** + **Claude Code**
- **jq** · **i3blocks**
- **eww** (optional) — standalone floating pill widget, see `config/eww/README.md`
- **PI Agent** (optional) — `npm i -g @mariozechner/pi-coding-agent`

```sh
sudo apt install jq i3blocks
```

## Install

```sh
git clone <repo-url> ~/code/agent-i3lands
~/code/agent-i3lands/bin/i3lands install
```

`i3lands install` will:

1. Back up `~/.claude/settings.json` → `settings.json.bak-YYYYMMDD-HHMM`
2. Merge Claude Code hook registrations (idempotent — safe to re-run)
3. Symlink every script in `bin/` → `~/.local/bin/` (`cc-hook`, `pi-hook`, `i3lands`, `i3blocks-agents`, `i3lands-eww-feed`, `i3lands-toggle`, ...)
4. Print i3blocks and i3 config snippets to paste manually

Then:

```sh
# Paste config/i3blocks.conf.snippet into ~/.config/i3blocks/config
# Paste config/i3.conf.snippet into ~/.config/i3/config
i3-msg restart
```

## Quick test

```sh
bash test/smoke.sh
```

All green → you're good.

## Usage

| What | How |
|------|-----|
| See active agents | i3blocks bar badge: `🤖 X/Y`, or eww pill widget |
| Open supported surface | `$mod+Shift+a` via `i3lands-toggle` (pill when `eww` is installed) |
| Open textual live view | `i3lands view --watch` |
| Jump to agent | Click a row in the pill, press `Enter` in keyboard-nav mode, or `i3lands jump <session_id>` |
| Focus agent | `i3lands focus <session_id>` |
| Send a message | `i3lands send <session_id> "run tests"` |
| Abort current run | `i3lands abort <session_id>` |
| Kill agent pane | `i3lands kill <session_id>` |
| Spawn agent in tmux | `i3lands spawn --agent pi --cwd /path "prompt"` |
| Reset stale eww pill/list windows | `i3lands reload` (`--i3-reload` / `--i3-restart` for safe i3 binds) |
| Clear done agents | Right-click i3blocks badge, or `i3lands clear --done` |
| List agents | `i3lands list` or `i3lands list --json` |
| Session detail | `i3lands status <session_id>` |
| Health check | `i3lands doctor` or `i3lands status` |

### Bar badge states

| Badge | Meaning |
|-------|---------|
| Red `N⚠ 🤖 X/Y` | At least one permission prompt — needs your decision |
| Cyan `🤖 X/Y` | At least one active or idle agent/subagent is still in flight |
| Dim `🤖 X/Y` | Only done agents remain in the queue; clear them when you're done |

## How it works

```
Claude Code (in tmux pane)
  └── hook events ──▶ bin/cc-hook
                           │
                           ▼
              ~/.claude/agent-queue.jsonl   ← single source of truth
                           │
          ┌────────────────┼─────────────────┐
          ▼                ▼                 ▼
     i3blocks badge   eww pill widget   i3lands CLI
     (count + click)  (click a row →     (jump/focus/send/
          │            i3lands jump)      spawn/kill/...)
          │                │                 │
          └────── tmux switch-client ─────────┘
```

### Queue schema

One JSON object per line in `~/.claude/agent-queue.jsonl`:

```json
{
  "session_id": "abc-123-uuid",
  "event": "idle_prompt | stop | subagent_done | permission_prompt",
  "tmux": "work:2.1",
  "tmux_attached_client": "/dev/pts/3",
  "cwd": "/home/user/my-repo",
  "project": "my-repo",
  "last_msg": "first 120 chars of last assistant message",
  "ts": "2026-04-15T22:01:33+02:00",
  "agent": "claude-code",
  "tool": "bash",
  "tool_summary": "npm test",
  "focus": "tool:bash",
  "progress": "running tests",
  "error": null
}
```

`tool`, `tool_summary`, `focus`, `progress`, and `error` are optional live-state fields. `i3lands list --json` and `i3lands status <id> --json` further enrich rows with `label`, `pane_title`, `session_name`, `sub_count`, `transcript_path`, `focused`, and `alive`.

### Queue ownership model

The JSONL queue is the authoritative control-plane state.

Two sidecar directories still exist, but only for narrow compatibility/runtime
reasons:
- `~/.claude/.agent-tool/<session_id>` — transient fallback for tool text on
  legacy scan-only rows that have not yet been enriched by hook-written queue
  metadata
- `~/.claude/.agent-subagent/<session_id>` — transient integer counter for live
  subagent fan-out, merged back into enriched rows as `sub_count`

Readers should prefer queue fields first and consult sidecars only for those
fallback cases.

### Hook events handled

| Claude Code event | Queue action |
|---|---|
| `Notification(idle_prompt)` | upsert `event=idle_prompt` |
| `Notification(permission_prompt)` | upsert `event=permission_prompt` |
| `Stop` | upsert `event=stop` |
| `SubagentStop` | ignored (internal noise) |
| `UserPromptSubmit` | upsert `event=active` |
| `SessionEnd` | remove entry |

PI Agent fires: `session_start`, `user_prompt`, `tool_call`, `tool_update`, `tool_result`, `message_complete`, `session_end`. No `permission_prompt` (pi has no permission popups). PI hooks also enrich the queue with live tool/progress/focus/error fields. See `extensions/pi/README.md`.

## Repo layout

```
agent-i3lands/
├── bin/
│   ├── cc-hook           # Claude hook dispatcher → queue
│   ├── pi-hook           # PI hook dispatcher → queue
│   ├── i3lands           # CLI: list/view/jump/send/spawn/doctor/install/...
│   ├── i3blocks-agents   # persistent i3blocks block (🤖 X/Y, signal=RTMIN+11)
│   ├── i3lands-eww-feed  # JSON feed for the eww pill widget
│   └── i3lands-toggle    # cleanly toggle the eww pill/list windows
├── config/
│   ├── claude-settings.json      # Claude hook registration template
│   ├── i3blocks.conf.snippet     # paste into i3blocks config
│   ├── i3.conf.snippet           # paste into i3 config
│   └── eww/                      # optional floating pill widget
├── extensions/
│   └── pi/                       # optional PI extension
├── lib/                          # shared queue/tmux/harness helpers
├── test/
│   ├── smoke.sh                  # end-to-end smoke test (98 assertions)
│   └── fixtures/                 # sample hook JSON payloads + transcripts
├── plan.md
└── README.md
```

## eww pill widget (optional)

For a standalone floating "Dynamic Island" pill at the top of the screen (no
i3bar involvement), agent-i3lands ships an [`eww`](https://github.com/elkowar/eww)
widget in `config/eww/`. It reads the same queue, aggregates counts and a
primary agent in jq (`bin/i3lands-eww-feed`), and surfaces them in a dark
rounded pill that autohides when the queue is empty. The feed also maintains a
small ordered-id cache so keyboard navigation is a file read, not a tmux scan
on every keypress. Click to expand the full agent list with a visible
keyboard-focus cue, then click a row or press Enter to jump to its tmux pane
and close the widget.

See `config/eww/README.md` for install + autostart + keybind recipes. The
recommended keybind goes through `i3lands-toggle`, so the expanded list gets
proper keyboard focus/mode handling, grabs only the navigation keys while the
`NAV LOCK` cue is visible, and never leaves orphan eww windows behind. If i3
reload/restart leaves a stale eww surface anyway, `i3lands reload` force-closes
only the i3lands eww windows and resets nav state; the optional config snippet
routes i3 reload/restart through that cleanup. The block is also printed by
`i3lands install` so you can paste-and-go.

## Phase 2 (planned)

- ~~PI Agent support~~ ✓ shipped (see `extensions/pi/README.md`)
- ~~`eww`-based floating Dynamic Island widget (macOS feel on i3)~~ ✓ shipped (see `config/eww/README.md`)
- Allow/Deny permission response from outside the TTY
- AskUserQuestion MCQ buttons in the widget
- Codex / Cursor / Gemini CLI support (same queue, different `agent` field)
- Sound alerts per event urgency
