# agent-i3lands

Dynamic Island for Linux/i3 + tmux + Claude Code and PI Agent. Open-source take on [Vibe Island](https://vibeisland.app).

Monitor Claude Code agents running in tmux panes, get clickable dunst notifications when they finish or need attention, and jump directly to the right pane with one keystroke.

## Requirements

- **i3wm** + **tmux** + **Claude Code**
- **jq** · **dunst** + **dunstify** · **i3blocks** · **rofi**
- **PI Agent** (optional) — `npm i -g @mariozechner/pi-coding-agent`

```sh
sudo apt install jq dunst i3blocks rofi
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
| Focus agent | `i3lands focus <session_id>` |
| Send a message | `i3lands send <session_id> "run tests"` |
| Abort current run | `i3lands abort <session_id>` |
| Kill agent pane | `i3lands kill <session_id>` |
| Spawn agent in tmux | `i3lands spawn --agent pi --cwd /path "prompt"` |
| Clear done agents | Right-click badge, or `i3lands clear --done` |
| List agents | `i3lands list` or `i3lands list --json` |
| Session detail | `i3lands status <session_id>` |
| Health check | `i3lands doctor` or `i3lands status` |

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
     (count + click)  (click = jump)   (rofi picker)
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
  "agent": "claude-code",
  "tool": "bash",
  "tool_summary": "npm test",
  "focus": "tool:bash",
  "progress": "running tests",
  "error": null
}
```

`tool`, `tool_summary`, `focus`, `progress`, and `error` are optional live-state fields. `i3lands list --json` and `i3lands status <id> --json` further enrich rows with `label`, `pane_title`, `session_name`, `sub_count`, `transcript_path`, `focused`, and `alive`.

### Hook events handled

| Claude Code event | Queue action | Notif urgency |
|---|---|---|
| `Notification(idle_prompt)` | upsert `event=idle_prompt` | normal |
| `Notification(permission_prompt)` | upsert `event=permission_prompt` | critical |
| `Stop` | upsert `event=stop` | normal |
| `SubagentStop` | ignored (internal noise) | — |
| `UserPromptSubmit` | upsert `event=active` | — |
| `SessionEnd` | remove entry | — |

PI Agent fires: `session_start`, `user_prompt`, `tool_call`, `tool_update`, `tool_result`, `message_complete`, `session_end`. No `permission_prompt` (pi has no permission popups). PI hooks also enrich the queue with live tool/progress/focus/error fields. See `extensions/pi/README.md`.

Focus-aware: no notification fires when the target pane is already the active window.

## Repo layout

```
agent-i3lands/
├── bin/
│   ├── cc-hook           # hook dispatcher (reads stdin JSON, writes queue)
│   ├── i3lands           # CLI: control plane (list/status/send/spawn/jump/doctor/...)
│   └── i3blocks-agents   # persistent i3blocks block (🤖 X/Y, signal=RTMIN+11)
├── config/
│   ├── claude-settings.json      # hook registration template
│   ├── i3blocks.conf.snippet     # paste into i3blocks config
│   └── i3.conf.snippet           # paste into i3 config
├── test/
│   ├── smoke.sh                  # end-to-end test (59 assertions)
│   └── fixtures/                 # sample hook JSON payloads + transcript
├── plan.md
└── README.md
```

## eww pill widget (optional)

For a standalone floating "Dynamic Island" pill at the top of the screen (no
i3bar involvement), agent-i3lands ships an [`eww`](https://github.com/elkowar/eww)
widget in `config/eww/`. It reads the same queue, aggregates counts and a
primary agent in jq (`bin/i3lands-eww-feed`), and surfaces them in a dark
rounded pill that autohides when the queue is empty. Click to expand the full
agent list, click a row to jump to its tmux pane.

See `config/eww/README.md` for install + autostart + keybind recipes. The
block is also printed by `i3lands install` so you can paste-and-go.

## Phase 2 (planned)

- ~~PI Agent support~~ ✓ shipped (see `extensions/pi/README.md`)
- ~~`eww`-based floating Dynamic Island widget (macOS feel on i3)~~ ✓ shipped (see `config/eww/README.md`)
- Allow/Deny permission response from outside the TTY
- AskUserQuestion MCQ buttons in the widget
- Codex / Cursor / Gemini CLI support (same queue, different `agent` field)
- Sound alerts per event urgency
