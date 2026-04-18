# agent-i3lands — Next Agent Handoff Plan

## Goal

Bring **Claude Code** as close as possible to the richer live-state metadata we just added for **PI Agent**, then upgrade the **Rofi UI** to consume the shared metadata model.

This is **not** a worktree task and **not** a Git/GitHub-awareness task.

---

## Executive take

Yes, Claude can support a meaningful subset of the same enhancement.

But don’t be sloppy about it:

- **PI** has real runtime events, including `tool_execution_update`, so it can expose true mid-tool progress.
- **Claude Code** has a **hook system**, not a first-class extension runtime like PI.
- Claude can still expose **better live state** via hooks, because the official hooks support:
  - common fields like `session_id`, `transcript_path`, `cwd`, `permission_mode`, `hook_event_name`
  - `PreToolUse`
  - `PostToolUse` with **`tool_input` + `tool_response`**
  - `PostToolUseFailure` with error metadata
  - `PermissionDenied` (auto mode only)
  - `Notification`, `Stop`, `SessionEnd`, `SubagentStart`, `SubagentStop`, `TaskCreated`, `TaskCompleted`, etc.

The **important limitation**: Claude docs expose **no true streaming tool-progress hook** analogous to PI’s `tool_execution_update`. So do **not** fake continuous progress as if parity existed. Claude gets **discrete** updates; PI gets **streaming** updates.

That means the right target is:

- a **shared queue schema** with optional live-state fields
- **best-effort Claude enrichment** from discrete hooks
- a **Rofi upgrade** that gracefully handles:
  - rich `progress` when present (PI)
  - no progress but strong tool/error/result metadata when absent (Claude)

---

## Findings from Claude docs that matter

These are the facts the implementation should honor.

### 1. Common hook input is already enough for queue correlation
Claude hooks receive JSON on stdin including:
- `session_id`
- `transcript_path`
- `cwd`
- `hook_event_name`
- sometimes `permission_mode`

That means current queue correlation logic remains valid.

### 2. `PostToolUse` is more useful than current `cc-hook` uses
Official docs say `PostToolUse` includes:
- `tool_input`
- `tool_response`

Current `cc-hook` only uses `PostToolUse` to clear sidecars and decrement Task counters. That leaves a lot of value on the table.

### 3. `PostToolUseFailure` exists and should be wired
Claude supports `PostToolUseFailure` with tool metadata + failure info.

Right now the config does **not** wire this event.

That is the easiest path to richer Claude-side error state.

### 4. `PermissionDenied` exists, but only in auto mode
Claude supports `PermissionDenied` when the auto-mode classifier denies a tool.

This is useful for state/UI, but:
- it does **not** replace `permission_prompt`
- it does **not** fire for manual denials
- it is not a general permission stream

### 5. No real streaming progress hook
There is no documented Claude hook equivalent of PI’s `tool_execution_update`.

So Claude should expose:
- current tool
- tool summary
- last successful tool result summary
- last failure summary
- permission-denied summary

But **not fake a progress bar** unless the data is genuinely present.

---

## Scope

### In scope
1. Extend Claude hook coverage and queue metadata parity.
2. Make `cc-hook` write the same optional live-state fields that `pi-hook` now writes where possible.
3. Upgrade Rofi picker/view rendering around the shared schema.
4. Extend tests and fixtures.

### Out of scope
- git awareness
- worktree UX
- GitHub awareness
- replacing tmux with a daemon/runtime
- turning Claude into a PI-style extension system

---

## Target shared queue contract

Keep the queue backward-compatible. Do **not** break existing readers.

Required legacy fields stay unchanged:
- `session_id`
- `event`
- `tmux`
- `tmux_attached_client`
- `cwd`
- `project`
- `last_msg`
- `ts`
- `agent`

Optional live-state fields to populate when available:
- `tool`
- `tool_summary`
- `focus`
- `progress`
- `error`
- `tool_call_id`

Notes:
- For Claude, `progress` will usually be `null` or absent. That is correct.
- For Claude, `focus` can still be meaningful, e.g. `tool:Bash`, `tool:Edit`, `permission:denied`, etc.
- Do **not** invent incompatible field names for Claude unless there is an actual new semantic that PI also cannot represent.

---

## Deliverable 1 — Extend Claude hook registration

### File
- `config/claude-settings.json`

### Add
- `PostToolUseFailure` → `~/.local/bin/cc-hook post_tool_failure`
- `PermissionDenied` → `~/.local/bin/cc-hook permission_denied`

### Optional, only if clearly useful and low-risk
- `SubagentStart` / `TaskCreated` / `TaskCompleted`

But don’t add random hook spam just because it exists. Every new event should have a concrete state/UI use.

### Constraints
- Keep merge/install behavior idempotent.
- Don’t duplicate existing hook commands during `i3lands install`.

---

## Deliverable 2 — Upgrade `cc-hook` from sidecar helper to live-state writer

### File
- `bin/cc-hook`

### Required refactor
Mirror the PI hook structure enough to avoid dumb duplication drift:
- helper to read payload fields
- helper to read current queue entry for a session
- helper to build optional metadata JSON
- keep notifications/focus behavior unchanged unless explicitly improved later

### Event behavior target

#### `user_prompt_submit`
- keep setting `event=active`
- clear transient tool/error state
- keep `last_msg` from prompt

#### `pre_tool`
- continue Task/subagent counter behavior
- write/update:
  - `tool`
  - `tool_summary`
  - `focus=tool:<tool_name>`
  - `tool_call_id` if present in payload
- preserve `last_msg` from the existing queue row
- keep sidecar behavior only if still needed by current picker/bar plumbing; do not duplicate state unnecessarily if the queue can fully own it

#### `post_tool`
Use `tool_response` to derive a compact result summary.

Expected behavior:
- clear transient sidecar if still used
- update queue row with:
  - `tool`
  - `tool_summary` (input summary or result summary if better)
  - `focus=tool:<tool_name>` or clear if better
  - `error=null`
  - `progress=null`
- preserve `event=active` unless Claude has separately entered a terminal state (`stop` comes later)

Important:
- `PostToolUse` is **after success**, not a completion of the whole agent.
- Don’t mark the session done here.

#### `post_tool_failure`
New handler.

Use failure payload to set:
- `tool`
- `tool_summary`
- `focus=tool:<tool_name>`
- `error=<compact failure summary>`
- `progress=null`

Leave session `event` as `active` unless official lifecycle says otherwise.

#### `permission_denied`
New handler.

Use for auto-mode denials only.

Set:
- `error=<reason>`
- `focus=permission:denied`
- maybe `tool` / `tool_summary` if present

Do **not** confuse this with `permission_prompt`.

#### `idle_prompt`, `permission_prompt`, `stop`, `session_end`
Keep existing behavior, but make sure optional live-state fields are cleared or preserved intentionally:
- `stop`: clear transient tool/progress, keep final `last_msg`
- `session_end`: remove entry and sidecars
- `permission_prompt`: can optionally set `focus=permission:prompt`

### Summary extraction rules
Implement compact deterministic summarizers for Claude payloads:
- prefer `.command`, `.file_path`, `.pattern`, `.url`, `.description`, `.prompt`, `.path`
- squash whitespace
- cap length
- never depend on fragile pretty-printed JSON

For `tool_response` summary:
- if it contains obvious text content, use that
- otherwise extract a terse semantic summary
- otherwise fall back to a compact JSON string

Do not overfit to one tool.

---

## Deliverable 3 — Rofi upgrade based on the unified schema

### Files
- `bin/i3lands`
- optionally `config/i3lands.rasi`

### Goal
Make Rofi reflect the richer state for both PI and Claude without assuming both harnesses expose identical fidelity.

### UI behavior target

Each row should be able to display:
- status label (`RUN`, `IDLE`, `DONE`, `PERM!`, etc.)
- pane title / project
- current tool
- short live detail:
  - PI: prefer `progress`, then `tool_summary`, then `last_msg`
  - Claude: prefer `error`, then result summary, then `tool_summary`, then `last_msg`
- session/source cue (`pi` vs `claude-code`) if useful
- subagent count if present

### Specific improvements to implement
1. **Second-line / richer row rendering** if Rofi theme can support it cleanly.
2. Color distinction for:
   - active
   - idle
   - done
   - permission prompt
   - failed / denied
3. Prefer queue-owned metadata over sidecars where possible.
4. Keep `view` as a faithful debug mirror of what picker shows.
5. `list --json` and `status <id> --json` must expose whatever the picker depends on.

### UX rule
Do not make Rofi flashy and useless.

The row should answer:
- what is running?
- where?
- on what tool?
- blocked or not?
- what needs my attention?

If the answer is hidden behind decorative nonsense, you failed.

---

## Deliverable 4 — Tests and fixtures

### Files
- `test/smoke.sh`
- `test/fixtures/*`

### Add fixtures for Claude events
At minimum:
- `post-tool-success.json`
- `post-tool-failure.json`
- `permission-denied.json`

Use realistic hook payload shapes from official docs.

### Extend smoke tests
Add assertions for Claude:
- `pre_tool` sets queue `tool` / `tool_summary` / `focus`
- `post_tool` can derive useful metadata from `tool_response`
- `post_tool_failure` sets `error`
- `permission_denied` sets permission-related error/focus state
- `list --json` and `status <id> --json` expose the enriched fields
- Rofi/view render path still works with mixed PI + Claude data

### Regression checks
Must keep passing:
- current queue behavior
- current PI harness tests
- current subagent counter tests
- current prune/view semantics

---

## Constraints

1. **No worktree work.**
2. **No git awareness work.**
3. Keep the queue schema backward-compatible.
4. Keep implementation simple and local.
5. Do not add new runtimes/dependencies just for this.
6. Do not claim Claude has streaming progress when it does not.
7. Prefer exact documented hook fields over transcript heuristics when available.
8. Do not break `i3lands install` merge behavior.

---

## Suggested implementation order

1. Extend `config/claude-settings.json`
2. Refactor `bin/cc-hook` helpers
3. Implement `post_tool_failure` and `permission_denied`
4. Upgrade `pre_tool` / `post_tool` queue metadata writing
5. Upgrade `bin/i3lands` row rendering / view
6. Add fixtures
7. Extend smoke tests
8. Run full validation

Do it in that order so you don’t style the UI around imaginary data.

---

## Validation checklist

### Automated
- `bash -n bin/cc-hook bin/i3lands test/smoke.sh lib/queue.sh`
- `bash test/smoke.sh`

### Manual dogfood
In a real tmux session with Claude Code:
1. Start a Claude session.
2. Trigger a tool call.
3. Confirm `i3lands list --json` shows Claude `tool` / `tool_summary`.
4. Trigger a successful tool result and verify post-tool metadata updates.
5. Trigger a failing tool and verify `error` surfaces.
6. If possible, test auto mode denial for `PermissionDenied`.
7. Open picker and verify the richer metadata is visible and useful.

### Completion bar
Done means:
- Claude has meaningful live-state parity with PI **where docs actually allow it**
- Rofi visibly benefits from the new metadata
- all smoke tests pass
- no worktree/git creep polluted the change

---

## Explicit non-goals for the implementing agent

Do **not**:
- add git branch/PR data
- add worktree commands
- redesign the entire bar
- introduce eww/gtk/qt
- invent fake progress values for Claude
- silently rewrite PI behavior unrelated to parity

---

## Final note to the next agent

The trap here is obvious: pretending “Claude hooks” and “PI runtime events” are the same thing.

They are not.

Your job is not fake symmetry.
Your job is to build a **shared control-plane contract** and let each harness contribute the truth it actually has.
