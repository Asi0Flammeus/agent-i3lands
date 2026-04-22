#!/usr/bin/env bash
# queue.sh — Queue helpers for agent-i3lands
# Logic extracted from bin/cc-hook. Source this; do not execute directly.
#
# Ownership model:
# - queue_path() JSONL is the authoritative per-session state store
# - queue_tool_dir() is a transient compatibility fallback for legacy rows that
#   lack hook-written tool metadata
# - queue_subagent_dir() stores live subagent counters, merged back into views
#   as derived `sub_count`
[[ -n "${__QUEUE_SH_SOURCED:-}" ]] && return 0
__QUEUE_SH_SOURCED=1

# ── Path accessors ────────────────────────────────────────────────────────────

queue_path()        { printf '%s' "${CC_QUEUE:-${HOME}/.claude/agent-queue.jsonl}"; }
queue_tool_dir()    { printf '%s' "${CC_TOOL_DIR:-${HOME}/.claude/.agent-tool}"; }
queue_subagent_dir(){ printf '%s' "${CC_SUBAGENT_DIR:-${HOME}/.claude/.agent-subagent}"; }

# ── Init ──────────────────────────────────────────────────────────────────────

queue_init() {
  local q; q="$(queue_path)"
  mkdir -p "$(dirname "$q")"
  touch "$q"
}

# ── Upsert / Remove ───────────────────────────────────────────────────────────

# queue_upsert <agent> <session_id> <event> <tmux_target> <tmux_client> <cwd> <last_msg> [extra_json]
queue_upsert() {
  local agent="$1" session_id="$2" event="$3" tmux_target="$4"
  local tmux_client="$5" cwd="$6" last_msg="$7" extra_json="${8:-}"
  local q; q="$(queue_path)"
  local entry tmp

  entry=$(jq -cn \
    --arg ag    "$agent" \
    --arg sid   "$session_id" \
    --arg ev    "$event" \
    --arg tmux  "$tmux_target" \
    --arg tty   "$tmux_client" \
    --arg cwd   "$cwd" \
    --arg proj  "$(basename "$cwd")" \
    --arg msg   "$last_msg" \
    --arg ts    "$(date -Iseconds)" \
    --arg extra "$extra_json" \
    '({session_id:$sid, event:$ev, tmux:$tmux, tmux_attached_client:$tty,
       cwd:$cwd, project:$proj, last_msg:$msg, ts:$ts, agent:$ag}
      + (((($extra | fromjson?) // {}) as $meta | if ($meta | type) == "object" then $meta else {} end)))') || return 0

  tmp=$(mktemp "${q}.tmp.XXXXXX")
  (
    flock -x 9
    jq -c --arg sid "$session_id" 'select(.session_id != $sid)' "$q" >"$tmp" 2>/dev/null || true
    printf '%s\n' "$entry" >>"$tmp"
    mv "$tmp" "$q"
  ) 9>>"$q"
}

# queue_remove <session_id>
queue_remove() {
  local session_id="$1"
  local q; q="$(queue_path)"
  local tmp
  tmp=$(mktemp "${q}.tmp.XXXXXX")
  (
    flock -x 9
    jq -c --arg sid "$session_id" 'select(.session_id != $sid)' "$q" >"$tmp" 2>/dev/null || true
    mv "$tmp" "$q"
  ) 9>>"$q"
}

# ── Tool sidecars (compatibility fallback only) ───────────────────────────────

# queue_tool_write <session_id> <tool> <summary>
queue_tool_write() {
  local sid="$1" tool="$2" summary="$3"
  local d; d="$(queue_tool_dir)"
  mkdir -p "$d"
  printf '%s\t%s\n' "$tool" "$summary" > "${d}/${sid}"
}

# queue_tool_clear <session_id>
queue_tool_clear() {
  local sid="$1"
  [[ -z "$sid" ]] && return 0
  rm -f "$(queue_tool_dir)/${sid}"
}

# ── Subagent counters (derived runtime state, not authoritative session rows) ─

# queue_subagent_incr <session_id>
queue_subagent_incr() {
  local sid="$1"
  [[ -z "$sid" ]] && return 0
  local d; d="$(queue_subagent_dir)"
  mkdir -p "$d"
  local f="${d}/${sid}"
  (
    flock -x 9
    local n=0
    [[ -s "$f" ]] && n=$(<"$f")
    printf '%d\n' $((n + 1)) > "$f"
  ) 9>>"$f"
}

# queue_subagent_decr <session_id>
queue_subagent_decr() {
  local sid="$1"
  [[ -z "$sid" ]] && return 0
  local d; d="$(queue_subagent_dir)"
  local f="${d}/${sid}"
  [[ -f "$f" ]] || return 0
  (
    flock -x 9
    local n=0
    [[ -s "$f" ]] && n=$(<"$f")
    n=$((n - 1))
    if (( n <= 0 )); then
      rm -f "$f"
    else
      printf '%d\n' "$n" > "$f"
    fi
  ) 9>>"$f"
}

# queue_subagent_clear <session_id>
queue_subagent_clear() {
  local sid="$1"
  [[ -z "$sid" ]] && return 0
  rm -f "$(queue_subagent_dir)/${sid}"
}

# ── Signal ────────────────────────────────────────────────────────────────────

queue_signal_bar() {
  # Idiomatic i3blocks path: tell i3blocks to forward SIGRTMIN+11 to the
  # block whose config has `signal=11`. This hits only the bash interpreter,
  # not the `/bin/sh -c` wrapper that i3blocks spawns (which would die on
  # USR1 and trigger a respawn).
  pkill -RTMIN+11 i3blocks 2>/dev/null && return 0
  # Fallback for setups without i3blocks: target the bash child directly,
  # pattern anchored so the `/bin/sh -c` wrapper doesn't match.
  pkill -USR1 -f 'bash.*/i3blocks-agents$' 2>/dev/null || true
}
