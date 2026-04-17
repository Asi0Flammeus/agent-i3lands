# agent-i3lands — Phase 1 Implementation Plan

> **Goal**: ship a working Linux/i3 equivalent of Vibe Island's core loop — **monitor Claude Code agents running in tmux, receive clickable notifications when they finish or need attention, jump directly to the corresponding tmux pane.**
>
> **Phase 1 scope**: the backbone. Hooks → queue → notif → jump. No fancy rendering yet. Ship something usable end-to-end in a few hours.

## Context

- **Reference product**: https://vibeisland.app (macOS-only, Swift/AppKit, $19.99). See `_daemon/work/2026-04-15-*-claude-vibeisland-recon.md` for full recon.
- **User setup**: Ubuntu + i3wm + tmux + zsh + Claude Code. Status bar currently at bottom; open to reshaping it.
- **Principle**: one canonical state file (`~/.claude/agent-queue.jsonl`) written by hooks, read by N consumers (bar + dunst + picker). Decouples hooks from rendering so Phase 2 (eww Dynamic Island) reuses the same backend.

### Phase 1.5: multi-harness refactor (shipped)

- Extracted a `lib/harness-*.sh` abstraction (`harness.sh` dispatcher + per-harness adapters) so hook scripts share queue/tmux/focus logic.
- Queue schema unchanged — `agent` field distinguishes `"claude-code"` vs `"pi"`.
- PI Agent wired via a TypeScript extension (`extensions/pi/i3lands.ts`) + `bin/pi-hook`, subscribing to PI lifecycle events. No `permission_prompt` (pi doesn't have permission popups).
- Codex / Cursor / Gemini CLI are now trivially addable: one `lib/harness-<name>.sh` adapter + one `bin/<name>-hook` script reusing the same queue contract.

## Architecture

```
 ┌──────────────────────────────────────────────────────────────┐
 │  Claude Code instance inside a tmux pane                     │
 │    ├─ hook: Notification(idle_prompt)  ──┐                   │
 │    ├─ hook: Stop                        ──┤                  │
 │    ├─ hook: SubagentStop                ──┼──▶ cc-hook       │
 │    └─ hook: UserPromptSubmit            ──┘    (bash script) │
 └──────────────────────────────────────────────────────────────┘
                              │
                              ▼
                ~/.claude/agent-queue.jsonl
                   (JSONL, single source of truth)
                              │
        ┌─────────────────────┼─────────────────────┐
        ▼                     ▼                     ▼
   i3blocks badge       dunst notif           tmux popup picker
   (count + click)      (--action=jump)       (fzf on queue)
        │                     │                     │
        └──────────── tmux switch-client -t S:W.P ──┘
```

## Components to build

### 1. `bin/cc-hook` — hook dispatcher
Single bash script handling all Claude Code hook events. Reads JSON on stdin, writes to queue, fires notif.

**Input**: stdin JSON `{session_id, transcript_path, cwd, hook_event_name, ...}` + env `$TMUX_PANE` (inherited from the tmux pane where Claude runs).

**Responsibilities**:
- Resolve tmux target: `tmux display-message -pt "$TMUX_PANE" '#S:#I.#P'` (null if not in tmux).
- Read last assistant message from `transcript_path` for notif body (tail JSONL, pick last `assistant` role turn).
- Upsert row in `~/.claude/agent-queue.jsonl` keyed by `session_id`.
- Skip notif if the pane is currently focused (active client + active window + active pane) → zero-noise.
- Fire `dunstify --action="jump,Jump"` with urgency per event.
- On action response `jump`, exec `tmux switch-client -t <target>` (or `tmux attach` if no client).
- Signal i3blocks: `pkill -RTMIN+10 i3blocks`.

**Events handled**:
| Event | Queue action | Notif urgency |
|---|---|---|
| `Notification` (matcher `idle_prompt`) | upsert, status=idle | normal |
| `Notification` (matcher `permission_prompt`) | upsert, status=permission | critical |
| `Stop` | upsert, status=done | normal |
| `SubagentStop` | upsert, status=subagent_done | low |
| `UserPromptSubmit` | remove by session_id | none |
| `SessionEnd` | remove by session_id | none |

### 2. `config/claude-settings.json` — hook registration
Drop-in for `~/.claude/settings.json` (or merge). Registers `cc-hook` for the six events above.

### 3. `bin/i3blocks-agents` — status bar block
Reads `~/.claude/agent-queue.jsonl` + the subagent sidecar dir, outputs `🤖 X/Y` (running/spawned, main + sub) with color-by-state. Handles `$BLOCK_BUTTON`:
- `1` (left) → `tmux display-popup -E "i3lands pick"`
- `3` (right) → clear done entries
- `2` (middle) → toggle pinned/minimized display

Signal: `RTMIN+10` for push refresh from hooks.

### 4. `bin/i3lands` — CLI (Bash, subcommands)
Operator interface. Subcommands:
- `i3lands list` — print queue, one line per entry
- `i3lands pick` — fzf-style picker, jump on select (used by tmux popup + i3blocks click)
- `i3lands clear [--done]` — remove done/all entries
- `i3lands jump <session_id>` — direct jump
- `i3lands status` — health check (queue exists, hooks installed, dunst running, tmux reachable)
- `i3lands install` — idempotent installer (see Component 6)

### 5. `config/i3blocks.conf.snippet` + `config/i3.conf.snippet`
- i3blocks block definition with `signal=10`, `interval=persist`, `markup=pango`
- i3 keybind: `$mod+Shift+a` → `exec tmux display-popup -E "i3lands pick"` (works from any workspace, attaches to last tmux session if needed)
- Optional: move i3bar to `position top` (commented, user-opt-in for Phase 2)

### 6. `bin/i3lands install` — installer
Idempotent. Does:
1. Backs up `~/.claude/settings.json` → `settings.json.bak-YYYYMMDD-HHMM`
2. Merges hook entries via `jq` (never overwrites existing hooks)
3. Symlinks `bin/*` → `~/.local/bin/`
4. Prints i3blocks/i3 snippets to stdout with instructions (doesn't auto-edit user's i3 config — they paste manually)
5. Runs `i3lands status` to verify

### 7. `test/smoke.sh` — end-to-end test
Scripted verification:
1. Create a fake Claude session → write test JSON to `cc-hook` stdin → assert queue has 1 entry with correct tmux target.
2. Fire another event for same session → assert upsert (still 1 entry, updated status).
3. Fire `UserPromptSubmit` → assert entry removed.
4. Verify `i3lands list` matches queue.
5. Verify dunst is reachable (`dunstctl count waiting` returns a number).

No mocks for tmux/dunst — they're real, UNIX philosophy, integration test over unit.

## Repo layout

```
agent-i3lands/
├── README.md             # user-facing quick start
├── plan.md               # this file (archived after Phase 1 ships)
├── bin/
│   ├── cc-hook           # Claude Code hook dispatcher
│   ├── pi-hook           # PI Agent hook dispatcher
│   ├── i3lands           # CLI
│   └── i3blocks-agents   # status bar block (🤖 X/Y)
├── lib/
│   ├── harness.sh        # harness dispatcher
│   ├── harness-claude.sh # Claude Code adapter
│   ├── harness-pi.sh     # PI Agent adapter
│   ├── queue.sh          # shared JSONL queue ops
│   └── tmux.sh           # shared tmux/focus helpers
├── extensions/
│   └── pi/
│       ├── i3lands.ts    # PI extension piping events to pi-hook
│       └── README.md
├── config/
│   ├── claude-settings.json          # hook registration template
│   ├── i3blocks.conf.snippet
│   └── i3.conf.snippet
├── test/
│   ├── smoke.sh
│   └── fixtures/         # sample hook JSON payloads
└── .gitignore
```

All bash (no compile step, no deps beyond `jq`, `tmux`, `dunst`, `fzf`). Fits the UNIX + bun/uv minimalism rule.

## Dependencies (runtime)

- `jq` — JSON parsing
- `tmux` — obvious
- `dunst` + `dunstify` — notif daemon with actions (X11-native, perfect for i3)
- `fzf` — picker (optional, falls back to numbered list if missing)
- `i3blocks` — status bar (user already has i3, so i3blocks or polybar is assumed; plan targets i3blocks but Phase 2 will add polybar/eww)

**All apt-installable. No Rust/Go/Node compile.**

## Decisions locked-in

1. **No `tcq` as dependency** — we looked at it, borrow ideas (focus-aware, JSONL queue, dedup by session) but write our own so we control the hook payload enrichment and Phase 2 extensions (permission Allow/Deny). Trading 2 hours of bash for long-term flexibility.
2. **JSONL over SQLite** — agents are ephemeral (seconds to minutes), queue rarely > 10 entries, grep-friendly, no locking issues for single-writer pattern.
3. **Bash over Rust/Go for Phase 1** — ship speed. If performance bites (unlikely with <100 events/day), rewrite `cc-hook` in a single-file binary later. The contract is the JSONL schema, not the implementation.
4. **dunst for notifs** — X11-native, already standard in i3 setups, actions via `--action=` work out of the box. No need for swaync (Wayland).
5. **i3blocks for bar in Phase 1** — lowest-friction. Phase 2 migrates rendering to eww for the Dynamic Island look.
6. **No Allow/Deny in Phase 1** — that's the hardest feature (Claude Code doesn't expose a way to respond to a permission prompt from outside the TTY; needs process-injection or interceptor). Deferred to Phase 3.

## Queue schema (contract)

`~/.claude/agent-queue.jsonl`, one JSON object per line:

```json
{
  "session_id": "abc-123-uuid",
  "event": "idle_prompt | stop | subagent_done | permission_prompt",
  "tmux": "work:2.1",
  "tmux_attached_client": "/dev/pts/3",
  "cwd": "/home/asi0/asi0-repos/foo",
  "project": "foo",
  "last_msg": "first 120 chars of assistant message",
  "ts": "2026-04-15T22:01:33+02:00",
  "agent": "claude-code"
}
```

This schema is the API. Anything that reads it (bar, picker, future eww widget) trusts these fields. `agent` field is forward-compat for adding Codex/Cursor later.

## Success criteria (Phase 1 done when)

- [ ] Start `claude` in tmux pane, send a prompt, wait for completion → dunst notif appears, clicking it jumps to the pane.
- [ ] i3blocks shows `claude:1` while agent active, disappears when user returns.
- [ ] `$mod+Shift+a` opens tmux popup with picker, Enter jumps to selected session.
- [ ] Running two concurrent agents in different tmux panes: both tracked, both jumpable, queue dedupes on repeat events.
- [ ] `test/smoke.sh` passes.
- [ ] `i3lands status` returns all green.
- [ ] Fresh machine: `git clone && ./bin/i3lands install` → works in < 2 minutes.

## Out of scope (Phase 2+)

- eww-based floating Dynamic Island widget at top of screen
- Allow/Deny permission response from outside the TTY
- AskUserQuestion MCQ buttons in the widget
- Sound alerts per event
- SSH/remote session aggregation

## Orchestration hints for `/orchestrate-team`

Natural parallelization (3-4 independent tracks):

1. **Track A — `cc-hook` + queue schema** (core, blocks everything else)
2. **Track B — `i3lands` CLI + picker** (depends on A schema only)
3. **Track C — `i3blocks-agents` block + config snippets** (depends on A schema only)
4. **Track D — `install` + `test/smoke.sh` + README** (integrates A+B+C)

Suggested team: one implementer per track, one reviewer agent running `simplify` + smoke test at the end. Track A writes the JSONL schema doc first (30 min) so B and C can start in parallel against a frozen contract.

Recommended model: Sonnet 4.6 for implementers (bash is dense but well-known), Opus for the reviewer (catches subtle bugs and suggests cross-track refactors).
