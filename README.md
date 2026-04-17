# agent-i3lands

Dynamic Island for Linux/i3 + tmux + Claude Code and PI Agent. Open-source take on [Vibe Island](https://vibeisland.app).

Monitor Claude Code agents running in tmux panes, get clickable dunst notifications when they finish or need attention, and jump directly to the right pane with one keystroke.

## Requirements

- **i3wm** + **tmux** + **Claude Code**
- **jq** · **dunst** + **dunstify** · **i3blocks**
- **fzf** (optional — fallback numbered picker if absent)
- **PI Agent** (optional) — `npm i -g @mariozechner/pi-coding-agent`

```sh
sudo apt install jq dunst fzf i3blocks
```

## Install

```sh
git clone <repo-url> ~/code/agent-i3lands
~/code/agent-i3lands/bin/i3lands install
```

`i3lands install` will:

1. Back up `~/.claude/settings.json` → `settings.json.bak-YYYYMMDD-HHMM`
2. Merge Claude Code hook registrations (idempotent — safe to re-run)
3. Symlink `bin/{cc-hook,pi-hook,i3lands,i3blocks-agents}` → `~/.local/bin/`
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

All green → you're good. One skip (dunst not running) is normal on a fresh machine; start dunst with `dunst &` and re-run.

## Usage

| What | How |
|------|-----|
| See active agents | i3blocks bar badge: `claude:N` |
| Open picker | `$mod+Shift+a` or left-click the badge |
| Jump to agent | Select in picker, or `i3lands jump <session_id>` |
| Clear done agents | Right-click badge, or `i3lands clear --done` |
| List agents | `i3lands list` |
| Health check | `i3lands status` |

### Bar badge colours

| Colour | Meaning |
|--------|---------|
| Yellow `claude:N` | At least one agent is idle, waiting for input |
| Red `claude:N⚠` | Permission prompt — needs your decision |
| Green `claude:N` | Agent(s) done |

## How it works

```
Claude Code (in tmux pane)
  └── hook events ──▶ bin/cc-hook
                           │
                           ▼
              ~/.claude/agent-queue.jsonl   ← single source of truth
                           │
          ┌────────────────┼────────────────┐
          ▼                ▼                ▼
     i3blocks badge   dunst notif      i3lands pick
     (count + click)  (click = jump)   (fzf picker)
          │                │                │
          └────── tmux switch-client ────────┘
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
  "agent": "claude-code" // "claude-code" | "pi" (forward-compat for more)
}
```

### Hook events handled

| Claude Code event | Queue action | Notif urgency |
|---|---|---|
| `Notification(idle_prompt)` | upsert `event=idle_prompt` | normal |
| `Notification(permission_prompt)` | upsert `event=permission_prompt` | critical |
| `Stop` | upsert `event=stop` | normal |
| `SubagentStop` | upsert `event=subagent_done` | low |
| `UserPromptSubmit` | remove entry | — |
| `SessionEnd` | remove entry | — |

PI Agent fires: `session_start`, `user_prompt`, `tool_call`, `tool_result`, `message_complete`, `session_end`. No `permission_prompt` (pi has no permission popups). See `extensions/pi/README.md`.

Focus-aware: no notification fires when the target pane is already the active window.

## Repo layout

```
agent-i3lands/
├── bin/
│   ├── cc-hook           # hook dispatcher (reads stdin JSON, writes queue)
│   ├── i3lands           # CLI: list / pick / clear / jump / status / install
│   └── i3blocks-agents   # persistent i3blocks block (🤖 X/Y, signal=RTMIN+11)
├── config/
│   ├── claude-settings.json      # hook registration template
│   ├── i3blocks.conf.snippet     # paste into i3blocks config
│   └── i3.conf.snippet           # paste into i3 config
├── test/
│   ├── smoke.sh                  # end-to-end test (21 assertions)
│   └── fixtures/                 # sample hook JSON payloads + transcript
├── plan.md
└── README.md
```

## Phase 2 (planned)

- ~~PI Agent support~~ ✓ shipped (see `extensions/pi/README.md`)
- `eww`-based floating Dynamic Island widget (macOS feel on i3)
- Allow/Deny permission response from outside the TTY
- AskUserQuestion MCQ buttons in the widget
- Codex / Cursor / Gemini CLI support (same queue, different `agent` field)
- Sound alerts per event urgency
