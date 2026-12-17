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

test("opencode-go is trimmed at load to the two roster rows with the clamp", () => {
  const { regs } = harness();
  const r = regs.find((x) => x.provider === "opencode-go")!;
  assert.deepEqual(ids(r), ["deepseek-v4.1-flash", "gpt-5.6-luna"]);
  const ds = r.config.models!.find((m) => m.id === "deepseek-v4.1-flash")!;
  assert.equal(ds.contextWindow, 420000);
  assert.equal(ds.maxTokens, 32768);
});

test("claude-bridge is trimmed at session_start with the bridge identity and zero cost", () => {
  const { regs } = harness();
  const r = regs.find((x) => x.provider === "claude-bridge")!;
  assert.deepEqual(ids(r), ["claude-sonnet-5-5", "claude-opus-5-5"]);
  assert.equal(r.config.api, "claude-bridge");
  assert.equal(r.config.baseUrl, "claude-bridge");
  for (const m of r.config.models!) {
    assert.deepEqual(m.cost, { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 });
  }
});

test("claude-bridge stays untouched when its provider is absent at session_start", () => {
  const { regs } = harness({ bridge: false });
  assert.equal(regs.some((x) => x.provider === "claude-bridge"), false);
});

test("a failing registration fails open (no throw, the other provider still trims)", () => {
  const { regs } = harness({ throws: "opencode-go" });
  assert.equal(regs.some((x) => x.provider === "opencode-go"), false);
  assert.equal(regs.some((x) => x.provider === "claude-bridge"), true);
});

test("the trimmed rows stay in sync with models.json, enabledModels and the roster", () => {
  const read = (p: string) => JSON.parse(readFileSync(new URL(p, import.meta.url), "utf8"));
  const models = read("../../models.json");
  const settings = read("../../settings.desired.json");
  const over = models.providers["opencode-go"].modelOverrides["deepseek-v4.1-flash"];
  const { regs } = harness();
  const ds = regs.find((x) => x.provider === "opencode-go")!.config.models!.find((m) => m.id === "deepseek-v4.1-flash")!;
  assert.equal(ds.contextWindow, over.contextWindow);
  assert.equal(ds.maxTokens, over.maxTokens);
  const cycle = (settings.enabledModels as string[]).filter((m) => m.startsWith("opencode-go/"));
  assert.deepEqual(cycle, ["opencode-go/deepseek-v4.1-flash"]);
  const readme = readFileSync(new URL("../../../../README.md", import.meta.url), "utf8");
  const kept = [
    ...regs.find((x) => x.provider === "opencode-go")!.config.models!.map((m) => m.id),
    ...regs.find((x) => x.provider === "claude-bridge")!.config.models!.map((m) => m.id),
  ];
  for (const id of kept) {
    assert.ok(readme.includes("`" + id + "`") || readme.includes("/" + id + "`"), "README lacks " + id);
  }
});
