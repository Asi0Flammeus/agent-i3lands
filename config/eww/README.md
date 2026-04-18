# agent-i3lands — eww pill widget

Standalone Dynamic-Island-style floating pill at the top-center of the screen
showing live AI agent state. **No bar integration needed** — it runs as its
own eww window, in parallel with (or instead of) the existing i3blocks block.

## Requirements

- [`eww`](https://github.com/elkowar/eww) — install manually (not shipped with this repo)
- `inotifywait` (preferred — instant updates) or polling fallback every 2s
- A color-emoji-capable font for the agent glyphs (`🤖 🅿 ✦ ●`). A Nerd Font
  (e.g. JetBrainsMono Nerd Font) is recommended so future icon upgrades work
  without font changes.

## Install

1. Install eww yourself (packaging varies per distro; see upstream).
2. Run `i3lands install` — this symlinks `i3lands-eww-feed` into
   `~/.local/bin/` alongside the rest of the CLI (`bin/*` auto-symlink loop).
3. Wire the widget into your eww config directory:
   ```sh
   # Either symlink directly (widget is the only thing in your eww config):
   ln -s "$(pwd)/config/eww/i3lands.yuck" ~/.config/eww/eww.yuck
   ln -s "$(pwd)/config/eww/i3lands.scss" ~/.config/eww/eww.scss
   # …or include from your own eww.yuck / eww.scss:
   #   (include "…/agent-i3lands/config/eww/i3lands.yuck")
   #   @import "…/agent-i3lands/config/eww/i3lands.scss";
   ```
4. Start the eww daemon (autostart on session):
   ```
   exec --no-startup-id eww daemon
   ```
5. Bind a key to toggle the pill on demand (default UX — pill stays hidden
   until you call it):
   ```
   bindsym Mod1+Shift+a exec --no-startup-id eww open --toggle i3lands-pill
   ```
   Press once to show the pill (leads with the primary agent), press again to
   hide it. Click the pill itself to expand the full agent list; click the ×
   button or any row to close.

   Prefer always-on? Replace the keybind with an autostart:
   ```
   exec --no-startup-id sh -c 'sleep 1; eww open i3lands-pill'
   ```

## Behavior

- **Hidden when the queue is empty** — the pill only appears when at least one
  agent is in flight.
- **Collapsed**: agent icon + primary agent's pane title + current tool (or
  error) + count badge (if > 1 agent) + red perm badge (if any waiting on
  permission).
- **Click the pill** → expands the full agent list.
- **Click a row** → `i3lands jump <session_id>` (switches tmux client to that
  pane) and collapses the pill.
- **Border color** of the collapsed pill reflects the worst current state:
  red (permission/error), yellow (idle), cyan (running), dim (all done).

## Data source

Reads the same `${CC_QUEUE:-~/.claude/agent-queue.jsonl}` as
`i3lands list --json`. The feed script aggregates counts and pre-selects a
primary agent in jq, so the yuck config stays logic-free.

Primary selection priority (first match wins, ties by most-recent `ts`):

1. `event == "permission_prompt"` — blocked on you
2. non-empty `error` — failed tool call
3. `event == "idle_prompt"` — waiting for your prompt
4. `event == "active"` — working
5. anything else (e.g. `stop`)

## Caveats

- Permission approval from the pill is **not** implemented — the widget only
  surfaces state. Approve/deny in the originating TTY.
- `eww` must be version ≥ 0.4 (tested against 0.4/0.5 yuck syntax).
- If the pill overlaps your i3bar, either bump `:y "4px"` in
  `i3lands.yuck` or move `bar { position bottom }` in your i3 config.

## Why a new feed script?

`i3blocks-agents` emits pango markup tuned for i3blocks. eww's `deflisten`
wants pure JSON on stdout, one object per line, for direct property access in
yuck. Shipping a dedicated feed keeps both surfaces independent — remove
either without touching the other.
