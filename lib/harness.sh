#!/usr/bin/env bash
# harness.sh — Harness abstraction layer for agent-i3lands
#
# Source guard
[[ -n "${__HARNESS_SH_SOURCED:-}" ]] && return 0
__HARNESS_SH_SOURCED=1

# ── CONTRACT ──────────────────────────────────────────────────────────────────
#
# Every harness module (lib/harness-<name>.sh) MUST implement these functions
# with the prefix  harness_<name>_  where <name> matches the filename stem
# (e.g. harness-claude.sh → prefix harness_claude_).
#
# Hyphens in <name> are replaced by underscores in function names.
#
#   harness_<n>_name()
#     → echo the agent name string written to the queue's `agent` field
#       (e.g. "claude-code", "pi")
#
#   harness_<n>_pid_filter()
#     → echo the process name pattern passed to  pgrep -x
#       (e.g. "claude", "pi")
#
#   harness_<n>_session_dir()
#     → echo the root directory where per-project session subdirs live
#       (e.g. "${HOME}/.claude/projects", "${HOME}/.pi/sessions")
#
#   harness_<n>_encode_cwd(cwd)
#     → echo the encoded path used as the subdirectory name under session_dir
#       for the given cwd  (e.g. "/home/asi0/proj" → "-home-asi0-proj")
#
#   harness_<n>_find_transcript(cwd)
#     → echo the absolute path to the most recent session file for cwd,
#       or empty string if none found
#
#   harness_<n>_extract_session_id(transcript_path)
#     → echo the session_id derived from the transcript filename
#       (typically: basename without extension)
#
#   harness_<n>_extract_last_msg(transcript_path)
#     → echo the last assistant text from the session file
#       (≤120 chars, newlines stripped), or empty string
#
#   harness_<n>_detect_state(transcript_path)
#     → echo exactly one of:  active | idle_prompt | permission_prompt | stop
#
#   harness_<n>_settings_path()
#     → echo the absolute path to the harness's settings/config file
#       (e.g. "${HOME}/.claude/settings.json")

# ── DISPATCHER ────────────────────────────────────────────────────────────────

# harness_dispatch <harness_name> <fn_name> [args...]
#
# Calls  harness_<harness_name>_<fn_name>  with any extra args.
# Sources lib/harness-<harness_name>.sh on demand if not yet loaded.
# Fails loudly (non-zero + stderr) if the harness module or function is absent.
harness_dispatch() {
  local harness_name="${1:?harness_dispatch: missing harness_name}"
  local fn_name="${2:?harness_dispatch: missing fn_name}"
  shift 2

  local module
  module="$(dirname "${BASH_SOURCE[0]}")/harness-${harness_name}.sh"

  if [[ ! -f "$module" ]]; then
    printf 'harness_dispatch: unknown harness "%s" (module not found: %s)\n' \
      "$harness_name" "$module" >&2
    return 1
  fi

  # Source the module if its guard variable is not yet set
  local guard_var
  printf -v guard_var '__HARNESS_%s_SH_SOURCED' \
    "$(printf '%s' "$harness_name" | tr 'a-z-' 'A-Z_')"
  if [[ -z "${!guard_var:-}" ]]; then
    # shellcheck source=/dev/null
    source "$module"
  fi

  # Translate hyphens → underscores to form a valid bash identifier
  local fn_sym="harness_${harness_name//-/_}_${fn_name}"
  if ! declare -f "$fn_sym" &>/dev/null; then
    printf 'harness_dispatch: function "%s" not implemented in harness "%s"\n' \
      "$fn_name" "$harness_name" >&2
    return 1
  fi

  "$fn_sym" "$@"
}

# ── LIST ──────────────────────────────────────────────────────────────────────

# harness_list
# Echoes available harness names, one per line, by globbing harness-*.sh files
# in the same directory as this script.
harness_list() {
  local dir
  dir="$(dirname "${BASH_SOURCE[0]}")"
  local f name
  for f in "${dir}"/harness-*.sh; do
    [[ -f "$f" ]] || continue
    name="$(basename "$f" .sh)"
    printf '%s\n' "${name#harness-}"
  done
}
