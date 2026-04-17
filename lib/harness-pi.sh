#!/usr/bin/env bash
# harness-pi.sh — PI Agent harness adapter for agent-i3lands
[[ -n "${__HARNESS_PI_SH_SOURCED:-}" ]] && return 0
__HARNESS_PI_SH_SOURCED=1

harness_pi_name()         { echo "pi"; }
harness_pi_pid_filter()   { echo "pi"; }
harness_pi_session_dir()  { echo "${HOME}/.pi/agent/sessions"; }
harness_pi_settings_path(){ echo "${HOME}/.pi/agent/settings.json"; }

# harness_pi_encode_cwd <cwd>
# /home/asi0/foo → --home-asi0-foo--
# (strip leading slash, replace remaining slashes with dashes, wrap with --)
harness_pi_encode_cwd() {
  printf -- '--%s--\n' "$(printf '%s' "$1" | sed 's|^/||; s|/|-|g')"
}

# harness_pi_find_transcript <cwd>
# Echoes the newest *.jsonl under the project session dir, or empty string.
harness_pi_find_transcript() {
  local cwd="${1:-}"
  local proj_dir
  proj_dir="$(harness_pi_session_dir)/$(harness_pi_encode_cwd "$cwd")"
  [[ -d "$proj_dir" ]] || { echo ""; return 0; }
  find "$proj_dir" -maxdepth 1 -name '*.jsonl' -printf '%T@ %p\n' 2>/dev/null \
    | sort -rn | head -1 | cut -d' ' -f2-
}

# harness_pi_extract_session_id <transcript_path>
# Filename: TIMESTAMP_UUID.jsonl → UUID
harness_pi_extract_session_id() {
  basename "$1" .jsonl | awk -F'_' '{print $NF}'
}

# harness_pi_extract_last_msg <transcript_path>
harness_pi_extract_last_msg() {
  local path="${1:-}"
  [[ -z "$path" || ! -f "$path" ]] && echo "" && return 0
  tac "$path" 2>/dev/null \
    | jq -r 'select(.type=="message" and .message.role=="assistant")
             | [.message.content[]? | select(.type=="text") | .text]
             | join(" ") | select(. != "")' 2>/dev/null \
    | head -1 | tr '\n' ' ' | head -c 120 || echo ""
}

# harness_pi_detect_state <transcript_path>
# Echoes one of: active | idle_prompt | stop
harness_pi_detect_state() {
  local path="${1:-}"
  [[ -z "$path" || ! -f "$path" ]] && echo "stop" && return 0

  local last
  last=$(tac "$path" 2>/dev/null | jq -c 'select(.type=="message")' 2>/dev/null | head -1) || last=""
  [[ -z "$last" ]] && { echo "stop"; return 0; }

  local role
  role=$(printf '%s' "$last" | jq -r '.message.role // empty' 2>/dev/null)
  local has_toolcall
  has_toolcall=$(printf '%s' "$last" | jq -r 'any(.message.content[]?; .type=="toolCall")' 2>/dev/null)

  case "$role" in
    user|toolResult) echo "active" ;;
    assistant) [[ "$has_toolcall" == "true" ]] && echo "active" || echo "idle_prompt" ;;
    *) echo "stop" ;;
  esac
}
