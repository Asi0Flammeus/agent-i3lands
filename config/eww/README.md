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
2. Run `i3lands install` — this symlinks all shipped helper scripts from
   `bin/` into `~/.local/bin/`, including `i3lands-eww-feed` and
   `i3lands-toggle`.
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
   bindsym Mod1+Shift+a exec --no-startup-id i3lands-toggle
   ```
   `i3lands-toggle` is the canonical path: with eww installed it opens the
   pill + expanded list with a selected first row and a visible `NAV LOCK`
   focus cue; pressing the keybind again closes all i3lands eww windows
   (pill + list), so you do not leave orphan surfaces behind. Without eww it
   falls back to a live textual surface via `i3lands view --watch`. Click the
   pill itself to expand the full agent list; click the × button to collapse
   back to the pill, or click any row to jump and close the widget.

   Prefer always-on? Replace the keybind with an autostart:
   ```
   exec --no-startup-id sh -c 'sleep 1; eww open i3lands-pill'
   ```

   If your i3 reload/restart keybinds can run while the list is visible,
   route them through the cleanup wrapper so eww does not leave stale X11
   windows behind:
   ```
   bindsym Mod1+Shift+c exec --no-startup-id i3lands reload --i3-reload
   bindsym Mod1+Shift+r exec --no-startup-id i3lands reload --i3-restart
   ```

## Behavior

- **Auto-visibility** — `i3lands-eww-feed` mirrors pill visibility to queue
  state: the pill auto-pops on `0 → N` (a new agent appears) and auto-hides
  on `N → 0` (queue drains). Intra-non-empty transitions are silent — if you
  manually close the pill while agents are still running, it stays closed
  until the queue empties and refills. Disable with
  `I3LANDS_EWW_AUTOHIDE=0` on the feed's environment.
- **Collapsed**: agent icon + tmux session name + primary agent's pane title +
  current tool (or error) + count badge (if > 1 agent) + red perm badge (if
  any waiting on permission).
- **Click the pill** → expands the full agent list and enters keyboard nav.
- **Click a row** → `i3lands jump <session_id>` (switches tmux client to that
  pane) and closes the widget.
- **Border color** of the collapsed pill reflects the worst current state.
  Red is reserved for *permission prompts only* (user input blocking the
  agent). Errors use orange so a one-off tool failure doesn't look like a
  permission request. Yellow = idle, cyan = running, dim = all done.
- **Keyboard navigation** — launching via `i3lands-toggle` or clicking the
  pill opens the list, selects the first row, shows a cyan `NAV LOCK` cue, and
  puts i3 into a dedicated `mode "i3lands"`. While that cue is visible,
  `↑/↓` or `j/k` are grabbed for navigation instead of being typed into the
  previously focused app. Keypresses read `${I3LANDS_CACHE_DIR}/agent_ids`, a
  feed-maintained ordered-id cache, so navigation stays fast even with many
  stale/running agents. `Enter` jumps to the selected agent's tmux pane and
  closes the widget; `Esc` collapses without jumping. Press the main keybind
  again to close both pill + list. See `config/i3.conf.snippet` for
  the mode definition.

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
- If you do not install `eww`, `i3lands-toggle` (and therefore the i3blocks
  left-click path and the recommended keybind) falls back to a live textual
  surface via `i3lands view --watch`.
- `eww` must be version ≥ 0.4 (tested against 0.4/0.5 yuck syntax).
- If the pill overlaps your i3bar, either bump `:y "4px"` in
  `i3lands.yuck` or move `bar { position bottom }` in your i3 config.

## Why a new feed script?

`i3blocks-agents` emits pango markup tuned for i3blocks. eww's `deflisten`
wants pure JSON on stdout, one object per line, for direct property access in
yuck. Shipping a dedicated feed keeps both surfaces independent — remove
either without touching the other.
