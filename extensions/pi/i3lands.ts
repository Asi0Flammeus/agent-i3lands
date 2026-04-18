/**
 * i3lands PI extension
 *
 * Pipes PI lifecycle events to pi-hook for i3lands integration.
 * Handlers await callHook so PI serializes them — prevents concurrent
 * pi-hook processes from racing on the shared queue flock.
 *
 * No hasUI guard — tracks all sessions (interactive and --print), matching
 * how cc-hook fires for all Claude Code sessions regardless of mode.
 */

import { execFile } from "node:child_process";
import type { ExtensionAPI, ExtensionContext } from "@mariozechner/pi-coding-agent";

const HOOK = "pi-hook";
const STATUS_KEY = "i3lands";

function truncate(text: string, max = 120): string {
  return text.replace(/\s+/g, " ").trim().slice(0, max);
}

function summarizeToolInput(input: unknown): string {
  if (!input || typeof input !== "object") return "";
  const data = input as Record<string, unknown>;
  const preferred = [
    data.command,
    data.file_path,
    data.pattern,
    data.url,
    data.description,
    data.prompt,
    data.path,
  ];
  for (const value of preferred) {
    if (typeof value === "string" && value.trim()) return truncate(value, 80);
  }
  if (typeof data.action === "string") return truncate(data.action, 80);
  try {
    return truncate(JSON.stringify(data), 80);
  } catch {
    return "";
  }
}

function summarizePartialResult(partialResult: unknown): string {
  if (partialResult == null) return "";
  if (typeof partialResult === "string") return truncate(partialResult, 80);
  if (Array.isArray(partialResult)) return truncate(JSON.stringify(partialResult), 80);
  if (typeof partialResult !== "object") return truncate(String(partialResult), 80);

  const data = partialResult as {
    content?: Array<{ type?: string; text?: string }>;
    details?: Record<string, unknown>;
    progress?: unknown;
    summary?: unknown;
    message?: unknown;
  };

  const textBlock = data.content?.find((item) => item?.type === "text" && item.text)?.text;
  if (typeof textBlock === "string" && textBlock.trim()) return truncate(textBlock, 80);

  const detailCandidates = [
    data.details?.summary,
    data.details?.progress,
    data.progress,
    data.summary,
    data.message,
  ];
  for (const value of detailCandidates) {
    if (typeof value === "string" && value.trim()) return truncate(value, 80);
    if (typeof value === "number") return String(value);
  }

  try {
    return truncate(JSON.stringify(partialResult), 80);
  } catch {
    return "";
  }
}

function setStatus(ctx: ExtensionContext, text: string): void {
  if (!ctx.hasUI) return;
  ctx.ui.setStatus(STATUS_KEY, text);
}

function callHook(eventTag: string, payload: Record<string, unknown>): Promise<void> {
  return new Promise((resolve) => {
    const child = execFile(
      HOOK,
      [eventTag],
      { timeout: 5000 },
      (err) => {
        if (err && (err as NodeJS.ErrnoException).code === "ENOENT") {
          process.stderr.write(
            `[i3lands] pi-hook not found in PATH — run: i3lands install\n`,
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
    setStatus(ctx, "RUN session started");
    await callHook("session_start", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
      transcript_path: ctx.sessionManager.getSessionFile() ?? "",
      has_ui: ctx.hasUI,
    });
  });

  pi.on("before_agent_start", async (event, ctx) => {
    const prompt = truncate(event.prompt, 120);
    setStatus(ctx, prompt ? `→ ${prompt}` : "RUN starting");
    await callHook("user_prompt", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
      transcript_path: ctx.sessionManager.getSessionFile() ?? "",
      prompt,
    });
  });

  pi.on("tool_execution_start", async (event, ctx) => {
    const toolSummary = summarizeToolInput(event.args ?? {});
    setStatus(ctx, toolSummary ? `${event.toolName} · ${toolSummary}` : `${event.toolName}`);
    await callHook("tool_call", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
      tool_call_id: event.toolCallId,
      tool_name: event.toolName,
      tool_input: event.args ?? {},
      tool_summary: toolSummary,
    });
  });

  pi.on("tool_execution_update", async (event, ctx) => {
    const progressSummary = summarizePartialResult(event.partialResult);
    const toolSummary = summarizeToolInput(event.args ?? {});
    const statusText = progressSummary
      ? `${event.toolName} · ${progressSummary}`
      : toolSummary
        ? `${event.toolName} · ${toolSummary}`
        : `${event.toolName}`;
    setStatus(ctx, statusText);
    await callHook("tool_update", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
      tool_call_id: event.toolCallId,
      tool_name: event.toolName,
      tool_input: event.args ?? {},
      tool_summary: toolSummary,
      partial_result: event.partialResult ?? null,
      progress_summary: progressSummary,
    });
  });

  pi.on("tool_execution_end", async (event, ctx) => {
    const resultSummary = summarizePartialResult(event.result);
    setStatus(ctx, resultSummary ? `${event.toolName} ✓ ${resultSummary}` : `${event.toolName} ✓`);
    await callHook("tool_result", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
      tool_call_id: event.toolCallId,
      tool_name: event.toolName,
      is_error: event.isError,
      result_summary: resultSummary,
    });
  });

  pi.on("message_end", async (event, ctx) => {
    const msg = event.message as { role?: string; stopReason?: string; errorMessage?: string };
    if (msg.role !== "assistant") return;
    if (msg.errorMessage) setStatus(ctx, `ERR ${truncate(msg.errorMessage, 120)}`);
    await callHook("message_complete", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
      transcript_path: ctx.sessionManager.getSessionFile() ?? "",
      stop_reason: msg.stopReason,
      error_message: msg.errorMessage,
    });
  });

  pi.on("session_shutdown", async (_event, ctx) => {
    setStatus(ctx, "");
    await callHook("session_end", {
      session_id: ctx.sessionManager.getSessionId(),
      cwd: ctx.cwd,
    });
  });
}
