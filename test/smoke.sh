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

# Isolated temp queue — never touches ~/.claude/agent-queue.jsonl
export CC_QUEUE="/tmp/i3lands-smoke-$$.jsonl"
QUEUE="$CC_QUEUE"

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

_cleanup() { rm -f "$QUEUE" "${QUEUE}.tmp."* 2>/dev/null || true; }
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
for s in cc-hook i3lands i3blocks-claude; do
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

# UserPromptSubmit removes entry
hook "user_prompt_submit" "$(jq -n --arg s "$SID" \
  '{session_id:$s, cwd:"/tmp/smoke-proj"}')"
assert_empty_queue "T08 user_prompt_submit removes queue entry"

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

# user_prompt_submit via fixture — pre-add its session, then fire
hook "stop" "$(jq -n --arg s "fixture-ups-00005" \
  '{session_id:$s, cwd:"/tmp/ups-proj"}')"
run_fixture "user_prompt_submit" "user-prompt-submit.json"
remaining="$(jq -rc 'select(.session_id == "fixture-ups-00005")' "$QUEUE" 2>/dev/null || true)"
[[ -z "$remaining" ]] \
  && _pass "T17 user-prompt-submit fixture removes its session" \
  || _fail "T17 user-prompt-submit fixture removes its session  (entry still present)"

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
# Summary
# ─────────────────────────────────────────────────────────────────────────────
printf '\n=== Results: %d passed, %d failed, %d skipped ===\n' "$PASS" "$FAIL" "$SKIP"
[[ "$FAIL" -eq 0 ]]
