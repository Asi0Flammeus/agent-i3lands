/**
 * i3lands PI extension
 *
 * Pipes PI lifecycle events to pi-hook for i3blocks/rofi integration.
 * Handlers await callHook so PI serializes them — prevents concurrent
 * pi-hook processes from racing on the shared queue flock.
 *
 * No hasUI guard — tracks all sessions (interactive and --print), matching
 * how cc-hook fires for all Claude Code sessions regardless of mode.
 */

import { execFile } from "node:child_process";
import type { ExtensionAPI } from "@mariozechner/pi-coding-agent";

const HOOK = "pi-hook";

// Awaitable wrapper. PI awaits async handlers, so awaiting here serializes
// pi-hook processes and prevents flock races on the shared queue file.
function callHook(eventTag: string, payload: Record<string, unknown>): Promise<void> {
  return new Promise((resolve) => {
    const child = execFile(
      HOOK,
      [eventTag],
      { timeout: 5000 },
      (err) => {
        if (err && (err as NodeJS.ErrnoException).code === "ENOENT") {
          process.stderr.write(
            `[i3lands] pi-hook not found in PATH — run: i3lands install pi\n`,
          );
        }
        resolve();
      },
    );
    child.stdin?.end(JSON.stringify(payload));
  });
}

export default function (pi: ExtensionAPI) {
  pi.on("session_start", async (_event, ctx) => {
    await callHook("session_start", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
      transcript_path: ctx.sessionManager.getSessionFile() ?? "",
    });
  });

  pi.on("before_agent_start", async (event, ctx) => {
    await callHook("user_prompt", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
      transcript_path: ctx.sessionManager.getSessionFile() ?? "",
      prompt: event.prompt.slice(0, 120).replace(/\n/g, " "),
    });
  });

  pi.on("tool_execution_start", async (event, ctx) => {
    await callHook("tool_call", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
      tool_name: event.toolName,
      tool_input: event.args ?? {},
    });
  });

  pi.on("tool_execution_end", async (event, ctx) => {
    await callHook("tool_result", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
      tool_name: event.toolName,
    });
  });

  pi.on("message_end", async (event, ctx) => {
    const msg = event.message as { role?: string };
    if (msg.role !== "assistant") return;
    await callHook("message_complete", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
      transcript_path: ctx.sessionManager.getSessionFile() ?? "",
    });
  });

  pi.on("session_shutdown", async (_event, ctx) => {
    await callHook("session_end", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
    });
  });
}
