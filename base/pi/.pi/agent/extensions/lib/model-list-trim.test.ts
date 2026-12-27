/**
 * model-list-trim.test.ts — the trim extension's registration and its roster sync.
 *
 * Dispatch-only: a fake `pi` captures registerProvider and the session_start
 * handler, so no pi process runs. Count is pinned by check.sh.
 */

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import modelListTrim from "../model-list-trim.ts";

type Reg = { provider: string; config: { models?: { id: string; [k: string]: unknown }[]; [k: string]: unknown } };

function harness(opts: { throws?: string; bridge?: boolean } = {}) {
  const regs: Reg[] = [];
  const handlers = new Map<string, (event: unknown, ctx: unknown) => void>();
  const pi = {
    registerProvider(provider: string, config: Reg["config"]) {
      if (opts.throws === provider) throw new Error("no api specified");
      regs.push({ provider, config });
    },
    on(event: string, fn: (event: unknown, ctx: unknown) => void) {
      handlers.set(event, fn);
    },
  };
  modelListTrim(pi as unknown as ExtensionAPI);
  const ctx = { modelRegistry: { getProvider: (id: string) => (opts.bridge === false ? undefined : { id }) } };
  handlers.get("session_start")?.({}, ctx);
  return { regs };
}

const ids = (r: Reg) => (r.config.models ?? []).map((m) => m.id);

test("opencode-go is not registered (pi holds no direct opencode-go credential)", () => {
  const { regs } = harness();
  assert.equal(regs.some((x) => x.provider === "opencode-go"), false);
});

test("claude-bridge is trimmed at session_start with the bridge identity and zero cost", () => {
  const { regs } = harness();
  const r = regs.find((x) => x.provider === "claude-bridge")!;
  assert.deepEqual(ids(r), ["claude-sonnet-5-5", "claude-opus-5-5"]);
  assert.equal(r.config.api, "claude-bridge");
  assert.equal(r.config.baseUrl, "claude-bridge");
  for (const m of r.config.models!) {
    assert.deepEqual(m.cost, { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 });
    // Anthropic's own Messages-API limits (2026-12 docs): 1M context, 128K output.
    assert.equal(m.contextWindow, 1000000, m.id + " contextWindow drifted");
    assert.equal(m.maxTokens, 128000, m.id + " maxTokens drifted");
  }
});

test("claude-bridge stays untouched when its provider is absent at session_start", () => {
  const { regs } = harness({ bridge: false });
  assert.equal(regs.some((x) => x.provider === "claude-bridge"), false);
});

test("a failing registration fails open (no throw, opencode-go stays unregistered)", () => {
  const { regs } = harness({ throws: "claude-bridge" });
  assert.equal(regs.some((x) => x.provider === "claude-bridge"), false);
  assert.equal(regs.some((x) => x.provider === "opencode-go"), false);
});

test("the trimmed rows stay in sync with models.json, enabledModels and the roster", () => {
  const read = (p: string) => JSON.parse(readFileSync(new URL(p, import.meta.url), "utf8"));
  const models = read("../../models.json");
  const settings = read("../../settings.desired.json");
  assert.equal("opencode-go" in models.providers, false, "models.json still declares opencode-go");
  const cycle = (settings.enabledModels as string[]).filter((m) => m.startsWith("opencode-go/"));
  assert.deepEqual(cycle, []);
  const readme = readFileSync(new URL("../../../../README.md", import.meta.url), "utf8");
  assert.equal(readme.includes("opencode-go/"), false, "README still names an opencode-go/ id");
  const { regs } = harness();
  for (const id of ids(regs.find((x) => x.provider === "claude-bridge")!)) {
    assert.ok(readme.includes("/" + id + "`"), "README lacks " + id);
  }
});
