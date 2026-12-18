/**
 * model-list-trim — keep the model catalogue pi EXPOSES to the documented rows.
 *
 * Why: Paseo reads pi's catalogue over RPC (`get_available_models`), which returns
 * `modelRuntime.getAvailableSnapshot()` and ignores `enabledModels` (that setting
 * scopes only pi's own picker and cycle). Untrimmed, the list is every model of
 * every provider — measured 2026-12-18: 17 claude-bridge + 6 magpie + 32 direct
 * opencode-go rows. magpie already matches the README roster through models.json,
 * and pi holds no direct opencode-go credential (pi auth logout, no models.json
 * block), so that provider never registers. Only claude-bridge needs trimming.
 *
 * - claude-bridge: its own package registers the provider, and it may load after
 *   this file, so the trim runs on `session_start` when the provider is present.
 *   Re-registration validates the config on its own, so it carries the bridge's own
 *   api/baseUrl/apiKey; `streamSimple` merges from the bridge's earlier
 *   registration. Measured 17 -> 2 (sonnet-5-5, opus-5-5).
 *
 * Fail-open: a failed re-registration leaves that provider's full list and logs to
 * stderr, so no session breaks on a PiG catalog change.
 *
 * shortcut: the definitions are snapshots of PiG's catalog (models-store.json,
 * 2026-12-18). lib/model-list-trim.test.ts pins the two kept ids to the README
 * roster; the cost/compat fields are not machine-checked — re-sync the rows when
 * `pig` updates.
 */

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

/** cost is all-zero by the bridge's own policy (usage comes from Claude Code). */
const CLAUDE_BRIDGE = [
  {
    id: "claude-sonnet-5-5",
    name: "Claude Sonnet 5.5",
    reasoning: true,
    input: ["text", "image"],
    contextWindow: 1000000,
    maxTokens: 128000,
    cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
    thinkingLevelMap: { off: null, minimal: null, low: "low", medium: "medium", high: "high", xhigh: "xhigh", max: "max" },
  },
  {
    id: "claude-opus-5-5",
    name: "Claude Opus 5.5",
    reasoning: true,
    input: ["text", "image"],
    contextWindow: 1000000,
    maxTokens: 128000,
    cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
    thinkingLevelMap: { off: null, minimal: null, low: "low", medium: "medium", high: "high", xhigh: "xhigh", max: "max" },
  },
];

/** The bridge's own provider identity, needed because the incoming config is validated alone. */
const BRIDGE_IDENTITY = { api: "claude-bridge", baseUrl: "claude-bridge", apiKey: "not-used" };

export default function modelListTrim(pi: ExtensionAPI): void {
  const register = (provider: string, config: Record<string, unknown>) => {
    try {
      (pi as unknown as { registerProvider(id: string, cfg: unknown): void }).registerProvider(provider, config);
    } catch (e) {
      console.error(`model-list-trim: ${provider} keeps its full catalog: ${e}`);
    }
  };
  pi.on("session_start", (_event, ctx) => {
    if (!ctx.modelRegistry.getProvider("claude-bridge")) return;
    register("claude-bridge", { ...BRIDGE_IDENTITY, models: CLAUDE_BRIDGE });
  });
}
