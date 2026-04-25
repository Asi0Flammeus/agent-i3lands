#!/usr/bin/env bash
# test/smoke.sh — end-to-end smoke test for agent-i3lands
#
# Run from repo root:
#   bash test/smoke.sh
#
# Prerequisites: jq (required). tmux optional — tests skip gracefully.
#
# cc-hook interface: cc-hook <event_tag> < payload.json
#   Event tags: idle_prompt | permission_prompt | stop | subagent_done |
#               user_prompt_submit | session_end
#
# Uses CC_QUEUE=/tmp/smoke-queue-$$.jsonl so the real ~/.claude/agent-queue.jsonl
# is never touched. Temp file is deleted on exit.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURES="${REPO_ROOT}/test/fixtures"
BIN="${REPO_ROOT}/bin"

# Isolated temp queue + tool/subagent sidecar dirs — never touches ~/.claude/
export CC_QUEUE="/tmp/i3lands-smoke-$$.jsonl"
export CC_TOOL_DIR="/tmp/i3lands-smoke-tools-$$"
export CC_SUBAGENT_DIR="/tmp/i3lands-smoke-subagents-$$"
# Smoke fixtures seed fake pane targets; the real tmux server on the host
# marks them dead, which the production feed filter would then drop. Turn
# that filter off for tests — the filter itself is covered by E10 / E11
# which inject `alive:true` explicitly.
export I3LANDS_FEED_FILTER_DEAD=0
QUEUE="$CC_QUEUE"
TOOL_DIR="$CC_TOOL_DIR"
SUBAGENT_DIR="$CC_SUBAGENT_DIR"
mkdir -p "$TOOL_DIR" "$SUBAGENT_DIR"

PASS=0; FAIL=0; SKIP=0

# ── output helpers ────────────────────────────────────────────────────────────

_pass() { printf 'PASS  %s\n' "$*"; PASS=$((PASS+1)); }
_fail() { printf 'FAIL  %s\n' "$*" >&2; FAIL=$((FAIL+1)); }
_skip() { printf 'SKIP  %s\n' "$*"; SKIP=$((SKIP+1)); }

assert_eq() {
  local got="$1" want="$2" label="$3"
  [[ "$got" == "$want" ]] && _pass "$label" || _fail "$label  (got='$got'  want='$want')"
}

assert_contains() {
  local hay="$1" needle="$2" label="$3"
  [[ "$hay" == *"$needle"* ]] && _pass "$label" || _fail "$label  (expected '$needle' in output)"
}

assert_empty_queue() {
  [[ ! -s "$QUEUE" ]] && _pass "$1" || _fail "$1  (queue unexpectedly non-empty)"
}

# ── prerequisites ─────────────────────────────────────────────────────────────

command -v jq &>/dev/null || { echo "FATAL: jq required (apt install jq)" >&2; exit 1; }

# ── queue teardown ────────────────────────────────────────────────────────────

_cleanup() {
  rm -f "$QUEUE" "${QUEUE}.tmp."* 2>/dev/null || true
  rm -rf "$TOOL_DIR" "$SUBAGENT_DIR" 2>/dev/null || true
}
trap _cleanup EXIT

reset_queue() { : > "$QUEUE"; }

# hook <event_tag> <json_string>
hook() { "${BIN}/cc-hook" "$1" <<< "$2"; }

# run_fixture <event_tag> <fixture_filename>
run_fixture() { "${BIN}/cc-hook" "$1" < "${FIXTURES}/$2"; }

echo ""
echo "=== agent-i3lands smoke test ==="
echo ""

# ─────────────────────────────────────────────────────────────────────────────
# Group 0 — Script executability
# ─────────────────────────────────────────────────────────────────────────────
echo "--- Group 0: executability ---"
for s in cc-hook i3lands i3blocks-agents pi-hook; do
  [[ -x "${BIN}/${s}" ]] \
    && _pass "${s} is executable" \
    || _fail "${s} is not executable  (fix: chmod +x ${BIN}/${s})"
done

# ─────────────────────────────────────────────────────────────────────────────
# Group 1 — Core queue logic
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 1: core queue logic ---\n'
reset_queue

SID="smoke0001-core"

hook "stop" "$(jq -n --arg s "$SID" \
  '{session_id:$s, cwd:"/tmp/smoke-proj"}')"

assert_eq "$(wc -l < "$QUEUE" | tr -d ' ')" "1"           "T01 Stop creates 1 queue entry"
assert_eq "$(jq -r '.event'      "$QUEUE")"  "stop"        "T02 Stop sets event=stop"
assert_eq "$(jq -r '.project'    "$QUEUE")"  "smoke-proj"  "T03 project derived from cwd basename"
assert_eq "$(jq -r '.session_id' "$QUEUE")"  "$SID"        "T04 session_id round-trips"
assert_eq "$(jq -r '.agent'      "$QUEUE")"  "claude-code" "T05 agent=claude-code"

# Upsert: same session, different event
hook "idle_prompt" "$(jq -n --arg s "$SID" \
  '{session_id:$s, cwd:"/tmp/smoke-proj"}')"

assert_eq "$(wc -l < "$QUEUE" | tr -d ' ')" "1"            "T06 upsert keeps 1 entry"
assert_eq "$(jq -r '.event' "$QUEUE")"       "idle_prompt"  "T07 upsert updates event field"

# UserPromptSubmit marks agent as active (real-time running state)
hook "user_prompt_submit" "$(jq -n --arg s "$SID" \
  '{session_id:$s, cwd:"/tmp/smoke-proj", prompt:"run the tests"}')"
assert_eq "$(wc -l < "$QUEUE" | tr -d ' ')" "1"           "T08a user_prompt_submit keeps entry"
assert_eq "$(jq -r '.event' "$QUEUE")"       "active"      "T08b user_prompt_submit sets event=active"

# ─────────────────────────────────────────────────────────────────────────────
# Group 2 — Multi-session
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 2: multi-session ---\n'
reset_queue

SA="smoke0002-sess-a"
SB="smoke0002-sess-b"

hook "stop" "$(jq -n --arg s "$SA" '{session_id:$s, cwd:"/tmp/proj-a"}')"
hook "stop" "$(jq -n --arg s "$SB" '{session_id:$s, cwd:"/tmp/proj-b"}')"

assert_eq "$(wc -l < "$QUEUE" | tr -d ' ')" "2" "T09 two distinct stop sessions → 2 queue entries"

hook "session_end" "$(jq -n --arg s "$SA" '{session_id:$s, cwd:"/tmp/proj-a"}')"

assert_eq "$(wc -l < "$QUEUE" | tr -d ' ')" "1"  "T10 session_end removes only its entry"
assert_eq "$(jq -r '.session_id' "$QUEUE")"  "$SB" "T11 remaining entry is the other session"

# ─────────────────────────────────────────────────────────────────────────────
# Group 3 — Queue schema
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 3: queue schema ---\n'
reset_queue

hook "stop" "$(jq -n --arg s "smoke0003-schema" \
  '{session_id:$s, cwd:"/tmp/schema-test"}')"

for field in session_id event ts agent cwd project; do
  val="$(jq -r ".$field // empty" "$QUEUE")"
  [[ -n "$val" ]] \
    && _pass "schema .$field present ('${val:0:40}')" \
    || _fail "schema .$field missing in queue entry"
done

# ─────────────────────────────────────────────────────────────────────────────
# Group 4 — i3lands list
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 4: i3lands list ---\n'
reset_queue

hook "stop" "$(jq -n --arg s "smoke0004-list" \
  '{session_id:$s, cwd:"/tmp/list-proj"}')"
assert_contains "$("${BIN}/i3lands" list)" "list-proj" "T12 i3lands list shows entry"
list_json="$("${BIN}/i3lands" list --json | head -1)"
assert_contains "$list_json" '"label":"DONE"' "T12b i3lands list --json enriches entries"
status_json="$("${BIN}/i3lands" status smoke0004-list --json)"
assert_contains "$status_json" '"session_id":"smoke0004-list"' "T12c i3lands status <id> --json resolves by prefix"

reset_queue
LIST="$("${BIN}/i3lands" list)"
[[ -z "$LIST" ]] \
  && _pass "T13 i3lands list is silent for empty queue" \
  || _fail "T13 i3lands list is silent for empty queue  (got: '$LIST')"

# ─────────────────────────────────────────────────────────────────────────────
# Group 5 — Fixture payloads
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 5: fixture payloads ---\n'

reset_queue
run_fixture "idle_prompt" "notification-idle.json"
assert_eq "$(jq -r '.event' "$QUEUE")" "idle_prompt"       "T14 notification-idle fixture → idle_prompt"

reset_queue
run_fixture "permission_prompt" "notification-permission.json"
assert_eq "$(jq -r '.event' "$QUEUE")" "permission_prompt" "T15 notification-permission fixture → permission_prompt"

reset_queue
run_fixture "stop" "stop.json"
assert_eq "$(jq -r '.event' "$QUEUE")" "stop"              "T16 stop fixture → stop"

# user_prompt_submit via fixture — pre-add its session, then fire; should flip event to active
hook "stop" "$(jq -n --arg s "fixture-ups-00005" \
  '{session_id:$s, cwd:"/tmp/ups-proj"}')"
run_fixture "user_prompt_submit" "user-prompt-submit.json"
ups_event="$(jq -rc --arg sid "fixture-ups-00005" 'select(.session_id == $sid) | .event' "$QUEUE" 2>/dev/null || true)"
[[ "$ups_event" == "active" ]] \
  && _pass "T17 user-prompt-submit fixture flips event to active" \
  || _fail "T17 user-prompt-submit fixture flips event to active  (got='$ups_event')"

reset_queue
run_fixture "subagent_done" "subagent-stop.json"
[[ ! -s "$QUEUE" ]] \
  && _pass "T18 subagent-stop fixture is ignored (internal noise)" \
  || _fail "T18 subagent-stop fixture is ignored (queue should stay empty)"

run_fixture "session_end" "session-end.json"
assert_empty_queue "T19 session-end fixture removes same-session entry"

# ─────────────────────────────────────────────────────────────────────────────
# Group 6 — Transcript extraction
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 6: transcript extraction ---\n'
reset_queue

hook "stop" "$(jq -n \
  --arg s "smoke0006-transcript" \
  --arg t "${FIXTURES}/transcript-sample.jsonl" \
  '{session_id:$s, cwd:"/tmp/transcript-proj", transcript_path:$t}')"

msg="$(jq -r '.last_msg // empty' "$QUEUE")"
[[ -n "$msg" ]] \
  && _pass "T20 last_msg extracted from transcript ('${msg:0:60}')" \
  || _fail "T20 last_msg extracted from transcript  (got empty string)"

# ─────────────────────────────────────────────────────────────────────────────
# Group 8 — Tool sidecar (pre_tool / post_tool) + prune + view
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 8: tool sidecar + prune + view ---\n'
reset_queue
rm -f "${TOOL_DIR}"/* 2>/dev/null || true

SID_T="smoke0008-tools"

# Seed an active entry (what user_prompt_submit would do)
hook "user_prompt_submit" "$(jq -n --arg s "$SID_T" \
  '{session_id:$s, cwd:"/tmp/tool-proj", prompt:"build the thing"}')"

# pre_tool writes a sidecar with tool name + summary
hook "pre_tool" "$(jq -n --arg s "$SID_T" \
  '{session_id:$s, cwd:"/tmp/tool-proj", tool_name:"Bash",
    tool_input:{command:"ls /tmp", description:"list files"}}')"

[[ -f "${TOOL_DIR}/${SID_T}" ]] \
  && _pass "T22 pre_tool writes sidecar file" \
  || _fail "T22 pre_tool writes sidecar file  (no file at ${TOOL_DIR}/${SID_T})"

tool_line="$(cat "${TOOL_DIR}/${SID_T}" 2>/dev/null || true)"
assert_contains "$tool_line" "Bash"      "T23 sidecar contains tool_name"
assert_contains "$tool_line" "ls /tmp"   "T24 sidecar contains tool_input summary"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .tool // empty' "$QUEUE" 2>/dev/null)" "Bash" "T24a pre_tool sets queue .tool"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .tool_summary // empty' "$QUEUE" 2>/dev/null)" "ls /tmp" "T24b pre_tool sets queue .tool_summary"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .focus // empty' "$QUEUE" 2>/dev/null)" "tool:Bash" "T24c pre_tool sets queue .focus"

# post_tool clears the sidecar and keeps queue metadata live
hook "post_tool" "$(jq -n --arg s "$SID_T" '{session_id:$s, tool_name:"Bash", tool_response:{stdout:"listed tmp files"}}')"
[[ ! -e "${TOOL_DIR}/${SID_T}" ]] \
  && _pass "T25 post_tool clears sidecar" \
  || _fail "T25 post_tool clears sidecar  (file still present)"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .tool // empty' "$QUEUE" 2>/dev/null)" "Bash" "T25a post_tool keeps queue .tool"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .tool_summary // empty' "$QUEUE" 2>/dev/null)" "listed tmp files" "T25b post_tool promotes tool_response summary"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .focus // empty' "$QUEUE" 2>/dev/null)" "tool:Bash" "T25c post_tool keeps queue .focus"

# post_tool_failure surfaces queue error state
hook "post_tool_failure" "$(cat "${FIXTURES}/post-tool-failure.json")"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .error // empty' "$QUEUE" 2>/dev/null)" "permission denied" "T25d post_tool_failure sets queue .error"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .focus // empty' "$QUEUE" 2>/dev/null)" "tool:Bash" "T25e post_tool_failure keeps queue .focus"

# permission_denied surfaces classifier denial state
hook "permission_denied" "$(cat "${FIXTURES}/permission-denied.json")"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .error // empty' "$QUEUE" 2>/dev/null)" "auto mode denied dangerous command" "T25f permission_denied sets queue .error"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .focus // empty' "$QUEUE" 2>/dev/null)" "permission:denied" "T25g permission_denied sets queue .focus"

# permission_prompt and stop should clear stale live state
hook "permission_prompt" "$(jq -n --arg s "$SID_T" '{session_id:$s,cwd:"/tmp/tool-proj"}')"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .focus // empty' "$QUEUE" 2>/dev/null)" "permission:prompt" "T25h permission_prompt sets queue .focus"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .error // empty' "$QUEUE" 2>/dev/null)" "" "T25i permission_prompt clears queue .error"
hook "stop" "$(jq -n --arg s "$SID_T" '{session_id:$s,cwd:"/tmp/tool-proj"}')"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .tool // empty' "$QUEUE" 2>/dev/null)" "" "T25j stop clears queue .tool"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .focus // empty' "$QUEUE" 2>/dev/null)" "" "T25k stop clears queue .focus"
assert_eq "$(jq -r --arg sid "$SID_T" 'select(.session_id == $sid) | .event // empty' "$QUEUE" 2>/dev/null)" "stop" "T25l stop sets queue .event"

# session_end clears both queue entry and sidecar
hook "pre_tool" "$(jq -n --arg s "$SID_T" \
  '{session_id:$s, tool_name:"Edit", tool_input:{file_path:"/tmp/foo.txt"}}')"
hook "session_end" "$(jq -n --arg s "$SID_T" '{session_id:$s}')"
[[ ! -e "${TOOL_DIR}/${SID_T}" ]] \
  && _pass "T26 session_end clears sidecar" \
  || _fail "T26 session_end clears sidecar  (file still present)"

# prune drops stale non-terminal entries
reset_queue
rm -f "${TOOL_DIR}"/* 2>/dev/null || true
# Write a queue entry with ts from 30 min ago
old_ts="$(date -Iseconds -d '30 minutes ago' 2>/dev/null || date -Iseconds)"
jq -cn --arg ts "$old_ts" '{
  session_id:"smoke0008-stale", event:"active", tmux:"",
  tmux_attached_client:"", cwd:"/tmp/stale", project:"stale",
  last_msg:"", ts:$ts, agent:"claude-code"
}' >> "$QUEUE"
# And a fresh non-tmux one that must survive the age-based fallback
fresh_ts="$(date -Iseconds)"
jq -cn --arg ts "$fresh_ts" '{
  session_id:"smoke0008-fresh", event:"idle_prompt", tmux:"",
  tmux_attached_client:"", cwd:"/tmp/fresh", project:"fresh",
  last_msg:"waiting", ts:$ts, agent:"claude-code"
}' >> "$QUEUE"

"${BIN}/i3lands" prune >/dev/null 2>&1 || true
stale_left="$(jq -rc 'select(.session_id == "smoke0008-stale")' "$QUEUE" 2>/dev/null || true)"
fresh_left="$(jq -rc 'select(.session_id == "smoke0008-fresh")' "$QUEUE" 2>/dev/null || true)"
[[ -z "$stale_left" ]] \
  && _pass "T27 prune drops stale active entry" \
  || _fail "T27 prune drops stale active entry  (still present)"
[[ -n "$fresh_left" ]] \
  && _pass "T28 prune keeps fresh non-tmux entry" \
  || _fail "T28 prune keeps fresh non-tmux entry  (was dropped)"

# view emits a 1:1 mirror of what the picker shows
reset_queue
rm -f "${TOOL_DIR}"/* 2>/dev/null || true
hook "idle_prompt" "$(jq -n --arg s "smoke0008-view" \
  '{session_id:$s, cwd:"/tmp/view-proj"}')"

view_out="$("${BIN}/i3lands" view 2>/dev/null)"
assert_contains "$view_out" "IDLE"  "T29 view shows status label"
view_out_raw="$("${BIN}/i3lands" view --raw 2>/dev/null)"
assert_contains "$view_out_raw" "foreground=" "T30 view --raw preserves pango markup"

# ─────────────────────────────────────────────────────────────────────────────
# Group 9 — Subagent counter (Task tool)
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 9: subagent counter ---\n'
reset_queue
rm -rf "${SUBAGENT_DIR}"/* 2>/dev/null || true

SID_S="smoke0009-subs"

# Seed a running agent
hook "user_prompt_submit" "$(jq -n --arg s "$SID_S" \
  '{session_id:$s, cwd:"/tmp/sub-proj", prompt:"dispatch subagents"}')"

# Three parallel Task dispatches
for _ in 1 2 3; do
  hook "pre_tool" "$(jq -n --arg s "$SID_S" \
    '{session_id:$s, tool_name:"Task", tool_input:{description:"subtask"}}')"
done
assert_eq "$(cat "${SUBAGENT_DIR}/${SID_S}" 2>/dev/null)" "3" "T31 three pre_tool(Task) → counter=3"

# Non-Task tool must not affect counter
hook "pre_tool" "$(jq -n --arg s "$SID_S" \
  '{session_id:$s, tool_name:"Bash", tool_input:{command:"ls"}}')"
assert_eq "$(cat "${SUBAGENT_DIR}/${SID_S}" 2>/dev/null)" "3" "T32 Bash tool does not touch counter"

# Two subagents return
for _ in 1 2; do
  hook "post_tool" "$(jq -n --arg s "$SID_S" '{session_id:$s, tool_name:"Task"}')"
done
assert_eq "$(cat "${SUBAGENT_DIR}/${SID_S}" 2>/dev/null)" "1" "T33 two post_tool(Task) → counter=1"

# Last subagent returns → sidecar deleted (count reaches 0)
hook "post_tool" "$(jq -n --arg s "$SID_S" '{session_id:$s, tool_name:"Task"}')"
[[ ! -e "${SUBAGENT_DIR}/${SID_S}" ]] \
  && _pass "T34 counter at 0 removes sidecar" \
  || _fail "T34 counter at 0 removes sidecar  (still present, contents='$(cat "${SUBAGENT_DIR}/${SID_S}")')"

# session_end clears subagent sidecar
hook "pre_tool" "$(jq -n --arg s "$SID_S" \
  '{session_id:$s, tool_name:"Task", tool_input:{description:"x"}}')"
hook "session_end" "$(jq -n --arg s "$SID_S" '{session_id:$s}')"
[[ ! -e "${SUBAGENT_DIR}/${SID_S}" ]] \
  && _pass "T35 session_end clears subagent sidecar" \
  || _fail "T35 session_end clears subagent sidecar  (still present)"

# Counter surfaces in view output
reset_queue
rm -rf "${SUBAGENT_DIR}"/* 2>/dev/null || true
hook "user_prompt_submit" "$(jq -n --arg s "smoke0009-display" \
  '{session_id:$s, cwd:"/tmp/disp-proj", prompt:"x"}')"
hook "pre_tool" "$(jq -n --arg s "smoke0009-display" \
  '{session_id:$s, tool_name:"Task", tool_input:{description:"y"}}')"
hook "pre_tool" "$(jq -n --arg s "smoke0009-display" \
  '{session_id:$s, tool_name:"Task", tool_input:{description:"z"}}')"
display_raw="$("${BIN}/i3lands" view --raw 2>/dev/null)"
assert_contains "$display_raw" "RUN◈2" "T36 view --raw shows subagent count inline with label"

# ─────────────────────────────────────────────────────────────────────────────
# Group 9b — Unified schema: picker reads queue fields (not sidecars) +
#            pango row honors error / focus:denied / progress
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 9b: unified schema in picker/view ---\n'
reset_queue
rm -rf "${TOOL_DIR}"/* "${SUBAGENT_DIR}"/* 2>/dev/null || true

# T37 — queue carries tool/tool_summary → picker_rows uses them, NOT sidecars.
# Plant a MISLEADING sidecar so we prove the queue wins.
SID_U="smoke-unified-01"
mkdir -p "$TOOL_DIR"
printf 'SidecarTool\tsidecar-summary\n' > "${TOOL_DIR}/${SID_U}"
jq -cn --arg s "$SID_U" --arg ts "$(date -Iseconds)" '{
  session_id:$s, event:"active", tmux:"", tmux_attached_client:"",
  cwd:"/tmp/unified-proj", project:"unified-proj", last_msg:"",
  ts:$ts, agent:"claude-code",
  tool:"QueueTool", tool_summary:"queue-summary", focus:"tool:QueueTool"
}' >> "$QUEUE"

view_raw_u="$("${BIN}/i3lands" view --raw 2>/dev/null)"
assert_contains "$view_raw_u" "QueueTool(queue-summary)" \
  "T37 picker uses queue tool/tool_summary (not sidecar)"
[[ "$view_raw_u" != *"SidecarTool"* ]] \
  && _pass "T37b picker ignores sidecar when queue has tool set" \
  || _fail "T37b picker ignores sidecar when queue has tool set  (saw SidecarTool in output)"

# T38 — error field renders red label color
reset_queue
rm -rf "${TOOL_DIR}"/* 2>/dev/null || true
SID_E="smoke-unified-err"
jq -cn --arg s "$SID_E" --arg ts "$(date -Iseconds)" '{
  session_id:$s, event:"active", tmux:"", tmux_attached_client:"",
  cwd:"/tmp/err-proj", project:"err-proj", last_msg:"",
  ts:$ts, agent:"claude-code",
  tool:"Bash", tool_summary:"npm test", focus:"tool:Bash",
  error:"command failed"
}' >> "$QUEUE"

view_raw_e="$("${BIN}/i3lands" view --raw 2>/dev/null)"
assert_contains "$view_raw_e" "foreground='#ff5555'>RUN" \
  "T38 pango row uses red label when error is set"
assert_contains "$view_raw_e" "✗" \
  "T38b pango row appends error glyph when error is set"

# T39 — focus == "permission:denied" overrides label to DENIED
reset_queue
SID_D="smoke-unified-denied"
jq -cn --arg s "$SID_D" --arg ts "$(date -Iseconds)" '{
  session_id:$s, event:"active", tmux:"", tmux_attached_client:"",
  cwd:"/tmp/denied-proj", project:"denied-proj", last_msg:"",
  ts:$ts, agent:"claude-code",
  tool:"Bash", tool_summary:"rm -rf /", focus:"permission:denied",
  error:"auto mode denied dangerous command"
}' >> "$QUEUE"

view_raw_d="$("${BIN}/i3lands" view --raw 2>/dev/null)"
assert_contains "$view_raw_d" "foreground='#ff5555'>DENIED</span>" \
  "T39 pango row label becomes DENIED when focus=permission:denied"

# T40 — progress replaces tool_summary in picker tool text
reset_queue
SID_P="smoke-unified-progress"
jq -cn --arg s "$SID_P" --arg ts "$(date -Iseconds)" '{
  session_id:$s, event:"active", tmux:"", tmux_attached_client:"",
  cwd:"/tmp/prog-proj", project:"prog-proj", last_msg:"",
  ts:$ts, agent:"pi",
  tool:"bash", tool_summary:"initial-input", progress:"running tests",
  focus:"tool:bash"
}' >> "$QUEUE"

view_raw_p="$("${BIN}/i3lands" view --raw 2>/dev/null)"
assert_contains "$view_raw_p" "bash(running tests)" \
  "T40 picker uses progress in place of tool_summary when progress set"
[[ "$view_raw_p" != *"bash(initial-input)"* ]] \
  && _pass "T40b picker does NOT show tool_summary when progress is set" \
  || _fail "T40b picker does NOT show tool_summary when progress is set  (saw initial-input)"

# T41 — plain view exposes FOCUS / PROGRESS / ERROR columns
view_plain_p="$("${BIN}/i3lands" view 2>/dev/null)"
assert_contains "$view_plain_p" "FOCUS"    "T41a view plain adds FOCUS column"
assert_contains "$view_plain_p" "PROGRESS" "T41b view plain adds PROGRESS column"
assert_contains "$view_plain_p" "ERROR"    "T41c view plain adds ERROR column"

# ─────────────────────────────────────────────────────────────────────────────
# Group 10 — PI harness
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 10: PI harness ---\n'

# pi_hook <event_tag> <json_string>  — same shape as the cc-hook helper above
pi_hook() { "${BIN}/pi-hook" "$1" <<< "$2"; }

# P01 — pi-hook is executable
[[ -x "${BIN}/pi-hook" ]] \
  && _pass "P01 pi-hook is executable" \
  || _fail "P01 pi-hook is not executable  (fix: chmod +x ${BIN}/pi-hook)"

# P02 — PI cwd encoding round-trip
(
  # shellcheck source=../lib/harness-pi.sh
  source "${REPO_ROOT}/lib/harness-pi.sh"
  enc="$(harness_pi_encode_cwd "/home/asi0/foo")"
  [[ "$enc" == "--home-asi0-foo--" ]] \
    && _pass "P02 harness_pi_encode_cwd → --home-asi0-foo--" \
    || _fail "P02 harness_pi_encode_cwd  (got='$enc')"
)

# P03 — message_complete with an assistant text (no toolCall) → idle_prompt
reset_queue
rm -rf "${TOOL_DIR}"/* "${SUBAGENT_DIR}"/* 2>/dev/null || true
pi_tx="${FIXTURES}/pi-session-sample.jsonl"
pi_payload="$(jq -c --arg p "$pi_tx" '.transcript_path = $p' "${FIXTURES}/pi-message-complete.json")"
pi_hook "message_complete" "$pi_payload"

assert_eq "$(wc -l < "$QUEUE" | tr -d ' ')" "1"           "P03a message_complete → 1 queue entry"
assert_eq "$(jq -r '.agent' "$QUEUE")"       "pi"          "P03b entry .agent == pi"
assert_eq "$(jq -r '.event' "$QUEUE")"       "idle_prompt" "P03c entry .event == idle_prompt"

# P04 — last_msg extracted from the fixture's final assistant text
pi_last_msg="$(jq -r '.last_msg // empty' "$QUEUE")"
assert_contains "$pi_last_msg" "pi done" "P04 .last_msg contains assistant text from fixture"

# P05 — tool_update enriches queue state with tool/progress metadata
pi_hook "tool_call" "$(jq -n '{session_id:"pi-smoke-0001",cwd:"/tmp/pi-smoke-proj",tool_call_id:"call-1",tool_name:"bash",tool_input:{command:"npm test"}}')"
pi_hook "tool_update" "$(jq -n '{session_id:"pi-smoke-0001",cwd:"/tmp/pi-smoke-proj",tool_call_id:"call-1",tool_name:"bash",tool_input:{command:"npm test"},progress_summary:"running tests"}')"
assert_eq "$(jq -r 'select(.session_id == "pi-smoke-0001") | .tool // empty' "$QUEUE")" "bash" "P05a tool_update sets .tool"
assert_eq "$(jq -r 'select(.session_id == "pi-smoke-0001") | .progress // empty' "$QUEUE")" "running tests" "P05b tool_update sets .progress"
assert_eq "$(jq -r 'select(.session_id == "pi-smoke-0001") | .focus // empty' "$QUEUE")" "tool:bash" "P05c tool_update sets .focus"

# P06 — session_end clears the queue entry
pi_hook "session_end" "$(cat "${FIXTURES}/pi-session-end.json")"
assert_empty_queue "P06 session_end removes pi-smoke entry"

# P07 — unknown event tag exits 0 (never break the caller)
set +e
bash "${BIN}/pi-hook" invalid_event_tag <<< '{"session_id":"x","cwd":"/tmp"}' >/dev/null 2>&1
pi_rc=$?
set -e
assert_eq "$pi_rc" "0" "P07 pi-hook unknown event tag exits 0"

# ─────────────────────────────────────────────────────────────────────────────
# Group 11 — eww feed script (bin/i3lands-eww-feed)
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 11: eww feed ---\n'

FEED="${BIN}/i3lands-eww-feed"

# E01 — feed script is present and executable
[[ -x "$FEED" ]] \
  && _pass "E01 i3lands-eww-feed is executable" \
  || _fail "E01 i3lands-eww-feed is not executable (fix: chmod +x ${FEED})"

# E02 — bash -n clean
if bash -n "$FEED" 2>/dev/null; then
  _pass "E02 i3lands-eww-feed bash -n clean"
else
  _fail "E02 i3lands-eww-feed bash -n FAILED"
fi

# E03 — empty queue → valid JSON snapshot with total:0 / primary:null / agents:[]
reset_queue
rm -rf "${TOOL_DIR}"/* "${SUBAGENT_DIR}"/* 2>/dev/null || true

feed_out="$("$FEED" --once 2>/dev/null || true)"
if jq -e '.total == 0 and .primary == null and (.agents | length) == 0' <<< "$feed_out" >/dev/null 2>&1; then
  _pass "E03 empty queue → total:0, primary:null, agents:[]"
else
  _fail "E03 empty-queue snapshot wrong  (got='$feed_out')"
fi

# E04 — single newline-terminated line (required for eww deflisten)
feed_lines="$(printf '%s' "$feed_out" | wc -l | tr -d ' ')"
# wc -l counts trailing newlines; printf %s drops the auto one, so a proper
# single-line newline-terminated emit reports "1" when we read the raw output
# without stripping. Re-capture without stripping to verify.
feed_raw="$("$FEED" --once 2>/dev/null || true)"
feed_nl="$(printf '%s' "$feed_raw" | awk 'END{print NR}')"
assert_eq "$feed_nl" "1" "E04 feed output is exactly one line"

# E05 — populated queue (perm + active + idle) → total:3, perm:1,
#       primary.event == permission_prompt
reset_queue
SID_PERM="eww-perm-001"
SID_ACTIVE="eww-active-002"
SID_IDLE="eww-idle-003"

# Write entries directly with ascending timestamps so ordering is deterministic.
jq -cn --arg s "$SID_ACTIVE" \
  '{session_id:$s, event:"active", tmux:"ewwtest:0.0", tmux_attached_client:"", cwd:"/tmp/eww-active", project:"eww-active", last_msg:"working", ts:"2026-04-18T10:00:00+02:00", agent:"claude-code"}' \
  >> "$QUEUE"
jq -cn --arg s "$SID_IDLE" \
  '{session_id:$s, event:"idle_prompt", tmux:"ewwtest:0.1", tmux_attached_client:"", cwd:"/tmp/eww-idle", project:"eww-idle", last_msg:"waiting", ts:"2026-04-18T10:01:00+02:00", agent:"claude-code"}' \
  >> "$QUEUE"
jq -cn --arg s "$SID_PERM" \
  '{session_id:$s, event:"permission_prompt", tmux:"ewwtest:0.2", tmux_attached_client:"", cwd:"/tmp/eww-perm", project:"eww-perm", last_msg:"may I?", ts:"2026-04-18T10:02:00+02:00", agent:"claude-code"}' \
  >> "$QUEUE"

feed_out="$("$FEED" --once 2>/dev/null || true)"
if jq -e '.total == 3 and .perm == 1 and .idle == 1 and .primary.event == "permission_prompt"' <<< "$feed_out" >/dev/null 2>&1; then
  _pass "E05 mixed queue → total:3, perm:1, primary=permission_prompt"
else
  _fail "E05 mixed-queue aggregation wrong  (got='$feed_out')"
fi

# E06 — primary is sorted first in .agents
if jq -e '.agents[0].session_id == "'"$SID_PERM"'"' <<< "$feed_out" >/dev/null 2>&1; then
  _pass "E06 agents[] is primary-first"
else
  _fail "E06 primary not first in agents[]  (got='$(jq -c .agents <<< "$feed_out")')"
fi

# E07 — when an agent has a non-empty .error AND no permission_prompt
#       outranks it, it becomes primary
reset_queue
SID_ERR="eww-err-004"
SID_RUN="eww-run-005"
jq -cn --arg s "$SID_RUN" \
  '{session_id:$s, event:"active", tmux:"ewwtest:1.0", tmux_attached_client:"", cwd:"/tmp/eww-run", project:"eww-run", last_msg:"tick", ts:"2026-04-18T11:00:00+02:00", agent:"claude-code"}' \
  >> "$QUEUE"
jq -cn --arg s "$SID_ERR" \
  '{session_id:$s, event:"active", tmux:"ewwtest:1.1", tmux_attached_client:"", cwd:"/tmp/eww-err", project:"eww-err", last_msg:"boom", ts:"2026-04-18T11:00:30+02:00", agent:"claude-code", error:"tool failed: EACCES"}' \
  >> "$QUEUE"

feed_out="$("$FEED" --once 2>/dev/null || true)"
if jq -e '.primary.session_id == "'"$SID_ERR"'" and (.primary.error // "") != "" and .error == 1' <<< "$feed_out" >/dev/null 2>&1; then
  _pass "E07 errored agent becomes primary (over plain active)"
else
  _fail "E07 error-priority wrong  (got='$feed_out')"
fi

# E08 — --once mode must NEVER invoke `eww` (autohide is long-running only).
#       Shadow `eww` on PATH with a tracer and confirm it was never called,
#       even when the queue is empty (the one case that would trigger autohide
#       in long-running mode).
reset_queue
EWW_TRACE_DIR="$(mktemp -d)"
cat > "${EWW_TRACE_DIR}/eww" <<'SH'
#!/usr/bin/env bash
printf 'called %s\n' "$*" >> "$(dirname "$0")/calls.log"
exit 0
SH
chmod +x "${EWW_TRACE_DIR}/eww"
PATH="${EWW_TRACE_DIR}:${PATH}" "$FEED" --once >/dev/null 2>&1 || true
if [[ ! -s "${EWW_TRACE_DIR}/calls.log" ]]; then
  _pass "E08 --once does not spawn eww (no autohide side effects in tests)"
else
  _fail "E08 --once invoked eww (got='$(cat "${EWW_TRACE_DIR}/calls.log")')"
fi
rm -rf "$EWW_TRACE_DIR"

# E09 — with I3LANDS_EWW_SYNC_TEST=1, cold-start with a NON-empty queue auto-
#       pops the pill via `eww open i3lands-pill`. Cold start with an EMPTY
#       queue must NOT fire anything.
#
# Each --once invocation starts fresh (no persisted _last_total), so:
#   - empty queue + SYNC_TEST=1  →  was_empty=1, is_empty=1  →  no call
#   - N>0   queue + SYNC_TEST=1  →  was_empty=1, is_empty=0  →  eww open

# E09a: empty cold start → no call
reset_queue
E09A="$(mktemp -d)"
cat > "${E09A}/eww" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/calls.log"
exit 0
SH
chmod +x "${E09A}/eww"
I3LANDS_EWW_SYNC_TEST=1 PATH="${E09A}:${PATH}" "$FEED" --once >/dev/null 2>&1 || true
if [[ ! -s "${E09A}/calls.log" ]]; then
  _pass "E09a cold-start empty queue → no eww call"
else
  _fail "E09a cold-start empty queue invoked eww (got='$(cat "${E09A}/calls.log")')"
fi
rm -rf "$E09A"

# E09b: non-empty cold start → `eww open i3lands-pill`
reset_queue
jq -cn --arg s "eww-autopop-001" \
  '{session_id:$s, event:"active", tmux:"pop:0.0", tmux_attached_client:"", cwd:"/tmp/pop", project:"pop", last_msg:"hi", ts:"2026-04-20T10:00:00+02:00", agent:"claude-code"}' \
  >> "$QUEUE"
E09B="$(mktemp -d)"
cat > "${E09B}/eww" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/calls.log"
exit 0
SH
chmod +x "${E09B}/eww"
I3LANDS_EWW_SYNC_TEST=1 PATH="${E09B}:${PATH}" "$FEED" --once >/dev/null 2>&1 || true
if grep -Fxq "open i3lands-pill" "${E09B}/calls.log" 2>/dev/null; then
  _pass "E09b cold-start non-empty queue → eww open i3lands-pill"
else
  _fail "E09b expected 'open i3lands-pill' (got='$(cat "${E09B}/calls.log" 2>/dev/null)')"
fi
rm -rf "$E09B"

# E10 — feed drops entries whose tmux pane has vanished (.alive == false).
# Re-enable the filter for this assertion (smoke disables it globally so
# other tests can seed fake pane targets without being swept up).
reset_queue
jq -cn --arg s "eww-dead-001" \
  '{session_id:$s, event:"active", tmux:"does-not-exist:0.0", tmux_attached_client:"", cwd:"/tmp/dead", project:"dead", last_msg:"", ts:"2026-04-20T10:00:00+02:00", agent:"claude-code"}' \
  >> "$QUEUE"
feed_out="$(I3LANDS_FEED_FILTER_DEAD=1 "$FEED" --once 2>/dev/null || true)"
if jq -e '.total == 0 and (.agents | length) == 0' <<< "$feed_out" >/dev/null 2>&1; then
  _pass "E10 feed drops entries whose tmux pane vanished (alive:false)"
else
  _fail "E10 feed still surfaces dead-pane entries  (got='$feed_out')"
fi

# E11 — feed dedupes by tmux pane: same pane reused by two sessions only
# shows the most recent. We can't make .alive true without real tmux, so
# simulate by injecting .alive:true into the queue directly.
reset_queue
jq -cn --arg s "eww-old-dup" --arg ts "2026-04-20T09:00:00+02:00" \
  '{session_id:$s, event:"active", tmux:"samepane:0.0", tmux_attached_client:"", cwd:"/tmp/samepane", project:"old", last_msg:"", ts:$ts, agent:"claude-code", alive:true}' \
  >> "$QUEUE"
jq -cn --arg s "eww-new-dup" --arg ts "2026-04-20T09:30:00+02:00" \
  '{session_id:$s, event:"idle_prompt", tmux:"samepane:0.0", tmux_attached_client:"", cwd:"/tmp/samepane", project:"new", last_msg:"", ts:$ts, agent:"claude-code", alive:true}' \
  >> "$QUEUE"
feed_out="$("$FEED" --once 2>/dev/null || true)"
if jq -e '.total == 1 and .agents[0].session_id == "eww-new-dup"' <<< "$feed_out" >/dev/null 2>&1; then
  _pass "E11 feed dedupes same-pane entries, keeping most recent ts"
else
  _fail "E11 feed did not dedupe by tmux pane  (got='$feed_out')"
fi

# E12 — _target_for_session resolves by prefix in a single jq call
reset_queue
jq -cn --arg s "eww-jump-xyz987" --arg ts "2026-04-20T10:00:00+02:00" \
  '{session_id:$s, event:"active", tmux:"jumptest:1.2", tmux_attached_client:"", cwd:"/tmp/jt", project:"jt", last_msg:"", ts:$ts, agent:"claude-code", alive:true}' \
  >> "$QUEUE"
# Pull _target_for_session via `i3lands jump` dry run is not available, so
# just exercise the exact jq path the helper uses. This guards against
# regressions in the fast-path filter.
got_target="$(jq -r --arg sid "eww-jump" '
  select(.session_id == $sid or (.session_id | startswith($sid)))
  | .tmux // empty
' "$QUEUE" | awk 'NF{print;exit}')"
assert_eq "$got_target" "jumptest:1.2" "E12 target lookup resolves by prefix"

# E09c: I3LANDS_EWW_AUTOHIDE=0 disables sync even when SYNC_TEST=1
reset_queue
jq -cn --arg s "eww-disable-002" \
  '{session_id:$s, event:"active", tmux:"pop:0.1", tmux_attached_client:"", cwd:"/tmp/off", project:"off", last_msg:"hi", ts:"2026-04-20T10:00:01+02:00", agent:"claude-code"}' \
  >> "$QUEUE"
E09C="$(mktemp -d)"
cat > "${E09C}/eww" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/calls.log"
exit 0
SH
chmod +x "${E09C}/eww"
I3LANDS_EWW_SYNC_TEST=1 I3LANDS_EWW_AUTOHIDE=0 PATH="${E09C}:${PATH}" "$FEED" --once >/dev/null 2>&1 || true
if [[ ! -s "${E09C}/calls.log" ]]; then
  _pass "E09c AUTOHIDE=0 disables sync (no eww call even with N>0)"
else
  _fail "E09c AUTOHIDE=0 still invoked eww (got='$(cat "${E09C}/calls.log")')"
fi
rm -rf "$E09C"

# ─────────────────────────────────────────────────────────────────────────────
# Group 12 — i3blocks click path
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 12: i3blocks click path ---\n'

# C01 — left-click prefers the supported eww pill surface when available
CLICK1="$(mktemp -d)"
cat > "${CLICK1}/eww" <<'SH'
#!/bin/sh
exit 0
SH
cat > "${CLICK1}/i3lands-toggle" <<'SH'
#!/bin/sh
d=${0%/*}
printf 'toggle\n' >> "$d/calls.log"
exit 0
SH
chmod +x "${CLICK1}/eww" "${CLICK1}/i3lands-toggle"
BLOCK_BUTTON=1 PATH="${CLICK1}:/usr/bin:/bin" "$(command -v bash)" "${BIN}/i3blocks-agents" >/dev/null 2>&1 || true
sleep 0.1
if grep -Fxq "toggle" "${CLICK1}/calls.log" 2>/dev/null; then
  _pass "C01 left-click uses i3lands-toggle when eww is installed"
else
  _fail "C01 left-click did not call i3lands-toggle"
fi
rm -rf "$CLICK1"

# C02 — without eww, left-click falls back to a live i3lands view popup
CLICK2="$(mktemp -d)"
cat > "${CLICK2}/tmux" <<'SH'
#!/bin/sh
d=${0%/*}
if [ "$1" = "info" ]; then
  exit 0
fi
if [ "$1" = "display-popup" ]; then
  printf '%s\n' "$*" >> "$d/calls.log"
  exit 0
fi
exit 1
SH
chmod +x "${CLICK2}/tmux"
BLOCK_BUTTON=1 PATH="${CLICK2}:/usr/bin:/bin" "$(command -v bash)" "${BIN}/i3blocks-agents" >/dev/null 2>&1 || true
sleep 0.1
if grep -Fq 'display-popup -E i3lands view --watch' "${CLICK2}/calls.log" 2>/dev/null; then
  _pass "C02 left-click falls back to tmux popup with i3lands view --watch"
else
  _fail "C02 left-click fallback popup command wrong  (got='$(cat "${CLICK2}/calls.log" 2>/dev/null)')"
fi
rm -rf "$CLICK2"

# C03 — if only the pill is visible, i3lands-toggle still closes the widget.
CLICK3="$(mktemp -d)"
cat > "${CLICK3}/eww" <<'SH'
#!/bin/sh
d=${0%/*}
if [ "$1" = "active-windows" ]; then
  printf 'i3lands-pill:open\n'
  exit 0
fi
printf '%s\n' "$*" >> "$d/calls.log"
exit 0
SH
cat > "${CLICK3}/i3-msg" <<'SH'
#!/bin/sh
exit 0
SH
chmod +x "${CLICK3}/eww" "${CLICK3}/i3-msg"
PATH="${CLICK3}:/usr/bin:/bin" "$(command -v bash)" "${BIN}/i3lands-toggle" >/dev/null 2>&1 || true
if grep -Fxq 'close i3lands-list' "${CLICK3}/calls.log" 2>/dev/null \
   && grep -Fxq 'close i3lands-pill' "${CLICK3}/calls.log" 2>/dev/null \
   && ! grep -Fxq 'open i3lands-list' "${CLICK3}/calls.log" 2>/dev/null; then
  _pass "C03 i3lands-toggle closes pill-only state"
else
  _fail "C03 i3lands-toggle pill-only behavior wrong  (got='$(cat "${CLICK3}/calls.log" 2>/dev/null)')"
fi
rm -rf "$CLICK3"

# C04 — i3lands-toggle falls back to tmux popup when eww is unavailable
CLICK4="$(mktemp -d)"
cat > "${CLICK4}/tmux" <<'SH'
#!/bin/sh
d=${0%/*}
if [ "$1" = "info" ]; then
  exit 0
fi
if [ "$1" = "display-popup" ]; then
  printf '%s\n' "$*" >> "$d/calls.log"
  exit 0
fi
exit 1
SH
chmod +x "${CLICK4}/tmux"
PATH="${CLICK4}:/usr/bin:/bin" "$(command -v bash)" "${BIN}/i3lands-toggle" >/dev/null 2>&1 || true
if grep -Fq 'display-popup -E i3lands view --watch' "${CLICK4}/calls.log" 2>/dev/null; then
  _pass "C04 i3lands-toggle falls back to tmux popup without eww"
else
  _fail "C04 i3lands-toggle fallback behavior wrong  (got='$(cat "${CLICK4}/calls.log" 2>/dev/null)')"
fi
rm -rf "$CLICK4"

# ─────────────────────────────────────────────────────────────────────────────
# Group 12b — i3lands reload cleanup
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 12b: reload cleanup ---\n'

RELOAD1="$(mktemp -d)"
cat > "${RELOAD1}/eww" <<'SH'
#!/bin/sh
d=${0%/*}
printf '%s\n' "$*" >> "$d/eww.log"
exit 0
SH
cat > "${RELOAD1}/i3-msg" <<'SH'
#!/bin/sh
d=${0%/*}
printf '%s\n' "$*" >> "$d/i3.log"
exit 0
SH
chmod +x "${RELOAD1}/eww" "${RELOAD1}/i3-msg"
I3LANDS_CACHE_DIR="${RELOAD1}/cache" PATH="${RELOAD1}:/usr/bin:/bin" "${BIN}/i3lands" reload --close-only >/dev/null 2>&1 || true
if grep -Fxq 'close i3lands-list' "${RELOAD1}/eww.log" 2>/dev/null \
   && grep -Fxq 'close i3lands-pill' "${RELOAD1}/eww.log" 2>/dev/null \
   && grep -Fxq -- '-q mode "default"' "${RELOAD1}/i3.log" 2>/dev/null \
   && [[ ! -f "${RELOAD1}/cache/nav_active" ]]; then
  _pass "R01 i3lands reload closes pill/list and resets i3/nav state"
else
  _fail "R01 i3lands reload cleanup wrong  (eww='$(cat "${RELOAD1}/eww.log" 2>/dev/null)' i3='$(cat "${RELOAD1}/i3.log" 2>/dev/null)')"
fi
rm -rf "$RELOAD1"

RELOAD2="$(mktemp -d)"
cat > "${RELOAD2}/eww" <<'SH'
#!/bin/sh
exit 0
SH
cat > "${RELOAD2}/i3-msg" <<'SH'
#!/bin/sh
d=${0%/*}
printf '%s\n' "$*" >> "$d/i3.log"
exit 0
SH
chmod +x "${RELOAD2}/eww" "${RELOAD2}/i3-msg"
PATH="${RELOAD2}:/usr/bin:/bin" "${BIN}/i3lands" reload --i3-reload --close-only >/dev/null 2>&1 || true
if grep -Fxq -- '-q reload' "${RELOAD2}/i3.log" 2>/dev/null; then
  _pass "R02 i3lands reload --i3-reload delegates to i3-msg reload after cleanup"
else
  _fail "R02 missing i3-msg reload call  (i3='$(cat "${RELOAD2}/i3.log" 2>/dev/null)')"
fi
rm -rf "$RELOAD2"

# ─────────────────────────────────────────────────────────────────────────────
# Group 13 — i3lands-nav + feed selection
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 13: i3lands-nav + selected_session_id ---\n'

NAV="${BIN}/i3lands-nav"

# N01 — script is executable + syntactically clean
[[ -x "$NAV" ]] \
  && _pass "N01 i3lands-nav is executable" \
  || _fail "N01 i3lands-nav is not executable  (fix: chmod +x ${NAV})"
if bash -n "$NAV" 2>/dev/null; then
  _pass "N01b i3lands-nav bash -n clean"
else
  _fail "N01b i3lands-nav bash -n FAILED"
fi

# Isolated cache dir so tests never touch ~/.cache/i3lands
NAV_CACHE="/tmp/i3lands-nav-cache-$$"
rm -rf "$NAV_CACHE"
mkdir -p "$NAV_CACHE"
trap 'rm -rf "$NAV_CACHE" "$QUEUE" "${QUEUE}.tmp."* "$TOOL_DIR" "$SUBAGENT_DIR" 2>/dev/null || true' EXIT

# Seed a deterministic 3-agent queue: perm outranks active outranks idle,
# so the ordered list (primary-first) is: perm, active, idle.
reset_queue
rm -rf "${TOOL_DIR}"/* "${SUBAGENT_DIR}"/* 2>/dev/null || true

N_PERM="nav-perm-01"
N_ACT="nav-active-02"
N_IDLE="nav-idle-03"
jq -cn --arg s "$N_ACT" \
  '{session_id:$s, event:"active", tmux:"navtest:0.1", tmux_attached_client:"", cwd:"/tmp/nav-a", project:"nav-a", last_msg:"", ts:"2026-04-21T10:00:00+02:00", agent:"claude-code"}' \
  >> "$QUEUE"
jq -cn --arg s "$N_IDLE" \
  '{session_id:$s, event:"idle_prompt", tmux:"navtest:0.2", tmux_attached_client:"", cwd:"/tmp/nav-i", project:"nav-i", last_msg:"", ts:"2026-04-21T10:01:00+02:00", agent:"claude-code"}' \
  >> "$QUEUE"
jq -cn --arg s "$N_PERM" \
  '{session_id:$s, event:"permission_prompt", tmux:"navtest:0.3", tmux_attached_client:"", cwd:"/tmp/nav-p", project:"nav-p", last_msg:"", ts:"2026-04-21T10:02:00+02:00", agent:"claude-code"}' \
  >> "$QUEUE"
I3LANDS_CACHE_DIR="$NAV_CACHE" "$FEED" --once >/dev/null 2>&1 || true

# Ordering convention — the nav helper uses the same sort as the feed:
#   sort_by(ts) | reverse | sort_by(prio)
# with prio(perm)=0, prio(error)=1, prio(idle)=2, prio(active)=3. In this
# fixture the queue is error-free, so the resulting ordered list is:
#   [0] N_PERM  (permission_prompt)
#   [1] N_IDLE  (idle_prompt)
#   [2] N_ACT   (active)

# N02 — no selection → "down" picks the FIRST agent (perm)
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" reset
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" down
assert_eq "$(cat "$NAV_CACHE/selection")" "$N_PERM" "N02 down from empty → first agent (perm)"

# N03 — "down" again advances to next agent (idle)
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" down
assert_eq "$(cat "$NAV_CACHE/selection")" "$N_IDLE" "N03 down advances to next"

# N04 — "down" past the last wraps to first
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" down   # idle → active
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" down   # active → perm (wrap)
assert_eq "$(cat "$NAV_CACHE/selection")" "$N_PERM" "N04 down wraps past last"

# N05 — "up" from first wraps to last (active)
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" up
assert_eq "$(cat "$NAV_CACHE/selection")" "$N_ACT" "N05 up wraps past first"

# N06 — "up" from empty picks LAST agent (active)
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" reset
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" up
assert_eq "$(cat "$NAV_CACHE/selection")" "$N_ACT" "N06 up from empty → last agent"

# N07 — "reset" clears the selection
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" reset
assert_eq "$(cat "$NAV_CACHE/selection" 2>/dev/null || true)" "" "N07 reset clears selection"

# N08 — feed --once with a matching selection echoes it in selected_session_id
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" down   # picks perm
sel_feed_out="$(I3LANDS_CACHE_DIR="$NAV_CACHE" "$FEED" --once 2>/dev/null || true)"
if jq -e --arg sid "$N_PERM" '.selected_session_id == $sid' <<< "$sel_feed_out" >/dev/null 2>&1; then
  _pass "N08 feed --once reflects current selection"
else
  _fail "N08 feed missing selected_session_id  (got='$sel_feed_out')"
fi

# N08b — lightweight watch stream exposes selection/nav_active without asking
# the heavy feed to rescan tmux on every keypress.
: > "$NAV_CACHE/nav_active"
watch_once="$(timeout 1 bash -c 'I3LANDS_CACHE_DIR="$1" "$2" watch | head -1' _ "$NAV_CACHE" "$NAV" 2>/dev/null || true)"
if jq -e --arg sid "$N_PERM" '.selected_session_id == $sid and .nav_active == true' <<< "$watch_once" >/dev/null 2>&1; then
  _pass "N08b nav watch emits lightweight selected/nav_active JSON"
else
  _fail "N08b nav watch output wrong  (got='$watch_once')"
fi
rm -f "$NAV_CACHE/nav_active"

# N09 — feed drops stale selections (session_id not in queue anymore)
printf 'ghost-session-id-does-not-exist' > "$NAV_CACHE/selection"
stale_feed_out="$(I3LANDS_CACHE_DIR="$NAV_CACHE" "$FEED" --once 2>/dev/null || true)"
if jq -e '.selected_session_id == ""' <<< "$stale_feed_out" >/dev/null 2>&1; then
  _pass "N09 feed empties selected_session_id when selection is stale"
else
  _fail "N09 feed did not clean stale selection  (got='$stale_feed_out')"
fi

# N10 — empty queue + any selection → selected_session_id == ""
reset_queue
printf 'irrelevant' > "$NAV_CACHE/selection"
empty_feed_out="$(I3LANDS_CACHE_DIR="$NAV_CACHE" "$FEED" --once 2>/dev/null || true)"
if jq -e '.total == 0 and .selected_session_id == ""' <<< "$empty_feed_out" >/dev/null 2>&1; then
  _pass "N10 feed reports empty selection on empty queue"
else
  _fail "N10 feed wrong on empty queue+selection  (got='$empty_feed_out')"
fi

# N11 — nav step with empty queue is a no-op (never errors, selection stays empty)
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" reset
set +e
I3LANDS_CACHE_DIR="$NAV_CACHE" "$NAV" down >/dev/null 2>&1
nav_rc=$?
set -e
assert_eq "$nav_rc" "0" "N11a nav down on empty queue exits 0"
assert_eq "$(cat "$NAV_CACHE/selection" 2>/dev/null || true)" "" "N11b nav down on empty queue leaves selection empty"

# N12/N13 — open selects the first row; collapse closes only the list; select closes all.
reset_queue
jq -cn --arg s "$N_PERM" \
  '{session_id:$s, event:"permission_prompt", tmux:"navtest:0.3", tmux_attached_client:"", cwd:"/tmp/nav-p", project:"nav-p", last_msg:"", ts:"2026-04-21T10:02:00+02:00", agent:"claude-code"}' \
  >> "$QUEUE"
I3LANDS_CACHE_DIR="$NAV_CACHE" "$FEED" --once >/dev/null 2>&1 || true
NAV_EWW="$(mktemp -d)"
cat > "${NAV_EWW}/eww" <<'SH'
#!/bin/sh
d=${0%/*}
if [ "$1" = "active-windows" ]; then
  [ -f "$d/list-active" ] && printf 'i3lands-list:open\n'
  [ -f "$d/pill-active" ] && printf 'i3lands-pill:open\n'
  exit 0
fi
printf '%s\n' "$*" >> "$d/eww.log"
[ "$1 $2" = "open i3lands-list" ] && : > "$d/list-active"
[ "$1 $2" = "open i3lands-pill" ] && : > "$d/pill-active"
[ "$1 $2" = "close i3lands-list" ] && rm -f "$d/list-active"
[ "$1 $2" = "close i3lands-pill" ] && rm -f "$d/pill-active"
exit 0
SH
cat > "${NAV_EWW}/i3-msg" <<'SH'
#!/bin/sh
d=${0%/*}
printf '%s\n' "$*" >> "$d/i3.log"
exit 0
SH
chmod +x "${NAV_EWW}/eww" "${NAV_EWW}/i3-msg"
I3LANDS_CACHE_DIR="$NAV_CACHE" PATH="${NAV_EWW}:$PATH" "$NAV" open >/dev/null 2>&1 || true
assert_eq "$(cat "$NAV_CACHE/selection" 2>/dev/null || true)" "$N_PERM" "N12a nav open selects first row"
if grep -Fxq 'open i3lands-pill' "${NAV_EWW}/eww.log" 2>/dev/null \
   && grep -Fxq 'open i3lands-list' "${NAV_EWW}/eww.log" 2>/dev/null \
   && grep -Fxq -- '-q mode "i3lands"' "${NAV_EWW}/i3.log" 2>/dev/null \
   && [[ -f "$NAV_CACHE/nav_active" ]]; then
  _pass "N12b nav open opens pill+list, enters i3lands mode, marks nav active"
else
  _fail "N12b nav open behavior wrong  (eww='$(cat "${NAV_EWW}/eww.log" 2>/dev/null)' i3='$(cat "${NAV_EWW}/i3.log" 2>/dev/null)')"
fi
: > "${NAV_EWW}/eww.log"
: > "${NAV_EWW}/i3.log"
I3LANDS_CACHE_DIR="$NAV_CACHE" PATH="${NAV_EWW}:$PATH" "$NAV" collapse >/dev/null 2>&1 || true
assert_eq "$(cat "$NAV_CACHE/selection" 2>/dev/null || true)" "" "N13a nav collapse clears selection"
if grep -Fxq 'close i3lands-list' "${NAV_EWW}/eww.log" 2>/dev/null \
   && grep -Fxq 'open i3lands-pill' "${NAV_EWW}/eww.log" 2>/dev/null \
   && ! grep -Fxq 'close i3lands-pill' "${NAV_EWW}/eww.log" 2>/dev/null \
   && grep -Fxq -- '-q mode "default"' "${NAV_EWW}/i3.log" 2>/dev/null \
   && [[ ! -f "$NAV_CACHE/nav_active" ]]; then
  _pass "N13b nav collapse closes list only, clears nav active, and leaves i3 mode"
else
  _fail "N13b nav collapse behavior wrong  (eww='$(cat "${NAV_EWW}/eww.log" 2>/dev/null)' i3='$(cat "${NAV_EWW}/i3.log" 2>/dev/null)')"
fi
: > "${NAV_EWW}/eww.log"
: > "${NAV_EWW}/i3.log"
printf '%s' "$N_PERM" > "$NAV_CACHE/selection"
: > "$NAV_CACHE/nav_active"
I3LANDS_CACHE_DIR="$NAV_CACHE" PATH="${NAV_EWW}:$PATH" "$NAV" select >/dev/null 2>&1 || true
assert_eq "$(cat "$NAV_CACHE/selection" 2>/dev/null || true)" "" "N13c nav select clears selection"
if grep -Fxq 'close i3lands-list' "${NAV_EWW}/eww.log" 2>/dev/null \
   && grep -Fxq 'close i3lands-pill' "${NAV_EWW}/eww.log" 2>/dev/null \
   && grep -Fxq -- '-q mode "default"' "${NAV_EWW}/i3.log" 2>/dev/null \
   && [[ ! -f "$NAV_CACHE/nav_active" ]]; then
  _pass "N13d nav select jumps then closes pill+list"
else
  _fail "N13d nav select close behavior wrong  (eww='$(cat "${NAV_EWW}/eww.log" 2>/dev/null)' i3='$(cat "${NAV_EWW}/i3.log" 2>/dev/null)')"
fi
rm -rf "$NAV_EWW"

# N14 — after i3 reload, eww active-windows may be empty while the X11 list
# window still exists. The nav helper must treat that as active and close it.
NAV_GHOST="$(mktemp -d)"
cat > "${NAV_GHOST}/eww" <<'SH'
#!/bin/sh
d=${0%/*}
if [ "$1" = "active-windows" ]; then
  exit 0
fi
printf '%s\n' "$*" >> "$d/eww.log"
exit 0
SH
cat > "${NAV_GHOST}/xdotool" <<'SH'
#!/bin/sh
if [ "$1 $2" = "search --class" ] && [ "$3" = "Eww" ]; then
  printf '424242\n'
  exit 0
fi
exit 0
SH
cat > "${NAV_GHOST}/xprop" <<'SH'
#!/bin/sh
printf 'WM_NAME(STRING) = "Eww - i3lands-list"\n'
exit 0
SH
cat > "${NAV_GHOST}/i3-msg" <<'SH'
#!/bin/sh
exit 0
SH
chmod +x "${NAV_GHOST}/eww" "${NAV_GHOST}/xdotool" "${NAV_GHOST}/xprop" "${NAV_GHOST}/i3-msg"
I3LANDS_CACHE_DIR="$NAV_CACHE" PATH="${NAV_GHOST}:/usr/bin:/bin" "$NAV" toggle >/dev/null 2>&1 || true
if grep -Fxq 'close i3lands-list' "${NAV_GHOST}/eww.log" 2>/dev/null \
   && grep -Fxq 'close i3lands-pill' "${NAV_GHOST}/eww.log" 2>/dev/null \
   && ! grep -Fxq 'open i3lands-list' "${NAV_GHOST}/eww.log" 2>/dev/null; then
  _pass "N14 nav toggle closes X11-detected ghost list when active-windows is empty"
else
  _fail "N14 ghost-list fallback wrong  (eww='$(cat "${NAV_GHOST}/eww.log" 2>/dev/null)')"
fi
rm -rf "$NAV_GHOST"

printf '\n=== Results: %d passed, %d failed, %d skipped ===\n' "$PASS" "$FAIL" "$SKIP"
[[ "$FAIL" -eq 0 ]]
