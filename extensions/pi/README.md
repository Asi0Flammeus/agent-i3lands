# i3lands PI extension

PI Agent extension that pushes session lifecycle events to `pi-hook` for i3lands bar/picker integration.

## Install

**Automatic** — `i3lands install` auto-symlinks when `pi` is detected on `PATH`.

**Manual**:

```sh
ln -s "$(pwd)/extensions/pi/i3lands.ts" ~/.pi/agent/extensions/i3lands.ts
```

## Uninstall

```sh
rm ~/.pi/agent/extensions/i3lands.ts
```

## Events observed

| PI event | pi-hook tag |
|---|---|
| `session_start` | `session_start` |
| `before_agent_start` | `user_prompt` |
| `tool_execution_start` | `tool_call` |
| `tool_execution_end` | `tool_result` |
| `message_end` | `message_complete` |
| `session_shutdown` | `session_end` |

## Limitations

No `permission_prompt` signal — PI has no permission popups by design (see [pi-mono](https://github.com/badlogic/pi-mono) README). The harness only surfaces `active` and `idle_prompt` states for PI sessions.

## Debugging

```sh
# Log every pi-hook invocation to ~/.claude/cc-hook.log
export CC_HOOK_DEBUG=1

# Fire an event manually
bash bin/pi-hook session_start <<< '{"session_id":"test","cwd":"/tmp","transcript_path":""}'
```
