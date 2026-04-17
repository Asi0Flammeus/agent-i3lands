#!/usr/bin/env bash
# tmux.sh — tmux helpers for agent-i3lands
# Logic extracted from bin/cc-hook and bin/i3lands. Source this; do not execute.
[[ -n "${__TMUX_SH_SOURCED:-}" ]] && return 0
__TMUX_SH_SOURCED=1

# tmux_target
# Resolves the current pane as S:W.P using $TMUX_PANE. Echoes empty if not in tmux.
tmux_target() {
  [[ -z "${TMUX_PANE:-}" ]] && echo "" && return 0
  tmux display-message -pt "${TMUX_PANE}" '#S:#I.#P' 2>/dev/null || echo ""
}

# tmux_client <target>
# Echoes the tty of the first client attached to the session owning target S:W.P.
tmux_client() {
  local target="${1:-}"
  [[ -z "$target" ]] && echo "" && return 0
  local sess="${target%%:*}"
  tmux list-clients -t "$sess" -F '#{client_tty}' 2>/dev/null | head -1 || echo ""
}

# tmux_is_focused <target>
# Returns 0 if target pane S:W.P is what the user is currently viewing.
tmux_is_focused() {
  local target="${1:-}"
  [[ -z "$target" ]] && return 1
  local sess="${target%%:*}"
  tmux list-clients -t "$sess" -F '#{client_name}' 2>/dev/null | grep -q . || return 1
  local state
  state=$(tmux display-message -pt "$target" -p '#{window_active}:#{pane_active}' 2>/dev/null) || return 1
  [[ "$state" == "1:1" ]]
}

# tmux_target_for_pid <pid>
# Resolves a process PID to its tmux pane in S:W.P format.
# Echoes the pane target, or empty string if the process isn't in a tmux pane.
tmux_target_for_pid() {
  local pid="${1:-}"
  [[ -z "$pid" ]] && echo "" && return 0

  local tty
  tty=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' ') || { echo ""; return 0; }
  [[ -z "$tty" || "$tty" == "?" ]] && { echo ""; return 0; }

  local -A tty_to_pane=()
  while IFS=$'\t' read -r ptty pane; do
    tty_to_pane["$ptty"]="$pane"
  done < <(tmux list-panes -a \
    -F $'#{pane_tty}\t#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null)

  printf '%s' "${tty_to_pane["/dev/$tty"]:-}"
}
