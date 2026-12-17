/**
 * model-list-trim — keep the model catalogue pi EXPOSES to the documented rows.
 *
 * Why: Paseo reads pi's catalogue over RPC (`get_available_models`), which returns
 * `modelRuntime.getAvailableSnapshot()` and ignores `enabledModels` (that setting
 * scopes only pi's own picker and cycle). Untrimmed, the list is every model of
 * every provider — measured 2026-12-18: 17 claude-bridge + 32 opencode-go + 6
 * magpie. magpie already matches the README roster through models.json, so only two
 * providers need trimming.
 *
 * - opencode-go: registered at load with the two documented rows (the direct
 *   escape hatch + the luna multimodal pick). A `models` array replaces the
 *   provider's whole list; measured 32 -> 2, and the 420k/32k clamp survives
 *   because models.json's modelOverrides apply after the extension layer.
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
 * 2026-12-18). lib/model-list-trim.test.ts pins the deepseek clamp to models.json
 * and the two kept ids to the README roster; the cost/compat fields are not
 * machine-checked — re-sync the rows when `pig` updates.
 */

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const OPENCODE_GO = [
  {
    id: "deepseek-v4.1-flash",
    name: "DeepSeek V4.1 Flash",
    reasoning: true,
    input: ["text", "image"],
    contextWindow: 420000,
    maxTokens: 32768,
    cost: { input: 0.15, output: 0.6, cacheRead: 0.003, cacheWrite: 0 },
    api: "openai-completions",
    baseUrl: "https://opencode.ai/inference/go/openai/v1",
    compat: {
      supportsStore: false,
      supportsDeveloperRole: false,
      supportsStrictMode: true,
      maxTokensField: "max_tokens",
      requiresReasoningContentOnAssistantMessages: true,
      thinkingFormat: "deepseek",
    },
    thinkingLevelMap: { off: null, minimal: null, low: "low", medium: null, high: "high", xhigh: null, max: "max" },
  },
  {
    id: "gpt-5.6-luna",
    name: "GPT-5.6 Luna",
    reasoning: true,
    input: ["text", "image"],
    contextWindow: 1050000,
    maxTokens: 128000,
    cost: {
      input: 0.2,
      output: 1.2,
      cacheRead: 0.02,
      cacheWrite: 0.25,
      tiers: [{ inputTokensAbove: 272000, input: 0.4, output: 1.8, cacheRead: 0.04, cacheWrite: 0.5 }],
    },
    api: "openai-responses",
    baseUrl: "https://opencode.ai/inference/go/openai/v1",
    compat: { sessionAffinityFormat: "openai-nosession", supportsMidConvoSystemMessages: true, supportsAdditionalTools: true },
    thinkingLevelMap: { off: null, minimal: null, low: "low", medium: "medium", high: "high", xhigh: "xhigh", max: "max" },
  },
];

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
  register("opencode-go", { models: OPENCODE_GO });
  pi.on("session_start", (_event, ctx) => {
    if (!ctx.modelRegistry.getProvider("claude-bridge")) return;
    register("claude-bridge", { ...BRIDGE_IDENTITY, models: CLAUDE_BRIDGE });
  });
}
