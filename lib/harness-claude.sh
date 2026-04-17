#!/usr/bin/env bash
# harness-claude.sh — Claude Code harness adapter for agent-i3lands
[[ -n "${__HARNESS_CLAUDE_SH_SOURCED:-}" ]] && return 0
__HARNESS_CLAUDE_SH_SOURCED=1

harness_claude_name()         { echo "claude-code"; }
harness_claude_pid_filter()   { echo "claude"; }
harness_claude_session_dir()  { echo "${HOME}/.claude/projects"; }
harness_claude_settings_path(){ echo "${HOME}/.claude/settings.json"; }

# harness_claude_encode_cwd <cwd>
# Replicates the encoding in bin/i3lands:627 exactly: replace '/' with '-'.
# /home/asi0/foo → -home-asi0-foo  (leading slash becomes leading dash)
harness_claude_encode_cwd() {
  printf '%s' "$1" | sed 's|/|-|g'
}

# harness_claude_find_transcript <cwd>
# Echoes the newest *.jsonl under the project session dir, or empty string.
harness_claude_find_transcript() {
  local cwd="${1:-}"
  local proj_dir
  proj_dir="$(harness_claude_session_dir)/$(harness_claude_encode_cwd "$cwd")"
  [[ -d "$proj_dir" ]] || { echo ""; return 0; }
  find "$proj_dir" -maxdepth 1 -name '*.jsonl' -printf '%T@ %p\n' 2>/dev/null \
    | sort -rn | head -1 | cut -d' ' -f2-
}

# harness_claude_extract_session_id <transcript_path>
harness_claude_extract_session_id() {
  basename "$1" .jsonl
}

# harness_claude_extract_last_msg <transcript_path>
# Verbatim port of _last_msg from bin/cc-hook lines 67-81.
harness_claude_extract_last_msg() {
  local path="${1:-}"
  [[ -z "$path" || ! -f "$path" ]] && echo "" && return 0
  tac "$path" 2>/dev/null \
    | grep '"role":"assistant"' \
    | jq -r '
        (.message.content // .content // "") as $c |
        if ($c | type) == "array" then
          [ $c[] | select(.type == "text") | .text ] | join(" ")
        else
          ($c | tostring)
        end | select(. != "")
      ' 2>/dev/null \
    | head -1 | tr '\n' ' ' | head -c 120 || echo ""
}

# harness_claude_detect_state <transcript_path>
# Echoes one of: active | idle_prompt | permission_prompt | stop
# Based on the type of the last user/assistant entry in the JSONL.
harness_claude_detect_state() {
  local path="${1:-}"
  [[ -z "$path" || ! -f "$path" ]] && echo "stop" && return 0
  local last_type
  last_type=$(tac "$path" 2>/dev/null \
    | jq -r 'select(.type == "user" or .type == "assistant") | .type' 2>/dev/null \
    | head -1) || last_type=""
  case "$last_type" in
    assistant) echo "idle_prompt" ;;
    user)      echo "active" ;;
    *)         echo "stop" ;;
  esac
}
