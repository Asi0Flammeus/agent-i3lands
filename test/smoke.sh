#!/usr/bin/env bash
# test/smoke.sh — end-to-end smoke test for agent-i3lands
#
# Run from repo root:
#   bash test/smoke.sh
#
# Prerequisites: jq (required). tmux and dunst optional — tests skip gracefully.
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

hook "stop"         "$(jq -n --arg s "$SA" '{session_id:$s, cwd:"/tmp/proj-a"}')"
hook "subagent_done" "$(jq -n --arg s "$SB" '{session_id:$s, cwd:"/tmp/proj-b"}')"

assert_eq "$(wc -l < "$QUEUE" | tr -d ' ')" "2" "T09 two distinct sessions → 2 queue entries"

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
assert_eq "$(jq -r '.event' "$QUEUE")" "subagent_done" "T18 subagent-stop fixture → subagent_done"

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
# Group 7 — Dunst reachability
# ─────────────────────────────────────────────────────────────────────────────
printf '\n--- Group 7: dunst ---\n'

if command -v dunstctl &>/dev/null && pgrep -x dunst &>/dev/null; then
  dunstctl count waiting &>/dev/null \
    && _pass "T21 dunst running and dunstctl responds" \
    || _fail "T21 dunst running but dunstctl failed"
else
  _skip "T21 dunst not running  (apt install dunst && dunst &)"
fi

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
# And a fresh one that must survive
hook "idle_prompt" "$(jq -n --arg s "smoke0008-fresh" \
  '{session_id:$s, cwd:"/tmp/fresh"}')"

"${BIN}/i3lands" prune >/dev/null 2>&1 || true
stale_left="$(jq -rc 'select(.session_id == "smoke0008-stale")' "$QUEUE" 2>/dev/null || true)"
fresh_left="$(jq -rc 'select(.session_id == "smoke0008-fresh")' "$QUEUE" 2>/dev/null || true)"
[[ -z "$stale_left" ]] \
  && _pass "T27 prune drops stale active entry" \
  || _fail "T27 prune drops stale active entry  (still present)"
[[ -n "$fresh_left" ]] \
  && _pass "T28 prune keeps fresh entry" \
  || _fail "T28 prune keeps fresh entry  (was dropped)"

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

# P05 — session_end clears the queue entry
pi_hook "session_end" "$(cat "${FIXTURES}/pi-session-end.json")"
assert_empty_queue "P05 session_end removes pi-smoke entry"

# P06 — unknown event tag exits 0 (never break the caller)
set +e
bash "${BIN}/pi-hook" invalid_event_tag <<< '{"session_id":"x","cwd":"/tmp"}' >/dev/null 2>&1
pi_rc=$?
set -e
assert_eq "$pi_rc" "0" "P06 pi-hook unknown event tag exits 0"

# ─────────────────────────────────────────────────────────────────────────────
# Summary
# ─────────────────────────────────────────────────────────────────────────────
printf '\n=== Results: %d passed, %d failed, %d skipped ===\n' "$PASS" "$FAIL" "$SKIP"
[[ "$FAIL" -eq 0 ]]
