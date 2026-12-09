/**
 * Settle Notify Extension
 *
 * One surface: the tmux window flag `@pi_waiting`, for when you are in tmux but in
 * another window. `tmux.conf` renders it as `!` in the window list and clears it when
 * the window is looked at, so it reads as an inbox rather than a log.
 *
 * `agent_settled`, never `agent_end`: pi may auto-retry, auto-compact and retry, or pick
 * up queued messages after `agent_end`, so flagging there fires mid-task. An ABORTED run
 * is skipped — Escape means the human is already looking. `agent_start` clears the flag
 * (the work resumed), and `ui_prompt_start` covers a blocking confirm/select, which is a
 * directly-reported "blocked" rather than one inferred from output.
 *
 * The desktop push this extension used to send was retired (2026-12): worktrunk's own
 * marker in `wt list` covers the cross-repo view. Fail-safe by construction: the flag is
 * cosmetic, so every path swallows its error instead of surfacing an extension failure.
 */

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

/** `tmux set-window-option` names this pane's window; a no-op outside tmux. */
const FLAG = "@pi_waiting";

/** Raise or clear the window flag; outside tmux there is no window to mark. */
async function flag(pi: ExtensionAPI, on: boolean): Promise<void> {
  const pane = process.env.TMUX_PANE;
  if (!process.env.TMUX || !pane) return;
  const args = on
    ? ["set-window-option", "-t", pane, FLAG, "1"]
    : ["set-window-option", "-u", "-t", pane, FLAG];
  try {
    await pi.exec("tmux", args, { timeout: 4000 });
  } catch {
    // Cosmetic. Silence, not a session error.
  }
}

export default function settleNotify(pi: ExtensionAPI): void {
  pi.on("agent_start", async () => {
    await flag(pi, false);
  });

  pi.on("agent_settled", async (event) => {
    if (event.aborted) return;
    await flag(pi, true);
  });

  pi.on("ui_prompt_start", async () => {
    await flag(pi, true);
  });
}
