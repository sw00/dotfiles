/**
 * settle-notify.test.ts — the extension's behaviour, with a fake `pi`.
 *
 * It lives in lib/ because that is where every suite this harness runs lives, but it
 * imports the extension itself: the handler is dispatch-only, so the whole module can be
 * driven by a stand-in for `pi.exec`/`pi.on` and never touch a real tmux server. Count is
 * pinned by check.sh.
 */

import assert from "node:assert/strict";
import { test } from "node:test";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import settleNotify from "../settle-notify.ts";

type Handler = (event: { aborted?: boolean }, ctx: { cwd: string }) => Promise<void>;
type Factory = (pi: ExtensionAPI) => void;

function harness(opts: { throws?: boolean } = {}, factory: Factory = settleNotify) {
  const handlers = new Map<string, Handler>();
  const calls: string[][] = [];
  const pi = {
    on(event: string, fn: Handler) {
      handlers.set(event, fn);
    },
    async exec(cmd: string, args: string[] = [], _options?: unknown) {
      if (opts.throws) throw new Error("no tmux server");
      calls.push([cmd, ...args]);
      return { stdout: "", code: 0 };
    },
  };
  factory(pi as unknown as ExtensionAPI);
  return { handlers, calls };
}

const ctx = { cwd: "/tmp/proj" };

const flagSets = (calls: string[][]) => calls.filter((c) => c[0] === "tmux" && c.includes("@pi_waiting") && c.at(-1) === "1");
const flagClears = (calls: string[][]) => calls.filter((c) => c[0] === "tmux" && c.includes("@pi_waiting") && c.includes("-u"));

function inTmux(): () => void {
  process.env.TMUX = "/tmp/tmux-1000/default,1,0";
  process.env.TMUX_PANE = "%1";
  return () => {
    delete process.env.TMUX;
    delete process.env.TMUX_PANE;
  };
}

test("settling raises the window flag", async () => {
  const reset = inTmux();
  try {
    const { handlers, calls } = harness();
    await handlers.get("agent_settled")!({ aborted: false }, ctx);
    assert.equal(flagSets(calls).length, 1);
  } finally {
    reset();
  }
});

test("an aborted run raises nothing (Escape means the human is there)", async () => {
  const reset = inTmux();
  try {
    const { handlers, calls } = harness();
    await handlers.get("agent_settled")!({ aborted: true }, ctx);
    assert.deepEqual(calls, []);
  } finally {
    reset();
  }
});

test("a blocking prompt raises the flag", async () => {
  const reset = inTmux();
  try {
    const { handlers, calls } = harness();
    await handlers.get("ui_prompt_start")!({}, ctx);
    assert.equal(flagSets(calls).length, 1);
  } finally {
    reset();
  }
});

test("a new run clears the flag (work resumed)", async () => {
  const reset = inTmux();
  try {
    const { handlers, calls } = harness();
    await handlers.get("agent_start")!({}, ctx);
    assert.equal(flagClears(calls).length, 1);
  } finally {
    reset();
  }
});

test("outside tmux there is no window to flag", async () => {
  const { handlers, calls } = harness();
  await handlers.get("agent_settled")!({ aborted: false }, ctx);
  assert.deepEqual(calls.filter((c) => c[0] === "tmux"), []);
});

test("a failing tmux is swallowed, never surfaced to the session", async () => {
  const reset = inTmux();
  try {
    const { handlers } = harness({ throws: true });
    await assert.doesNotReject(handlers.get("agent_settled")!({ aborted: false }, ctx));
  } finally {
    reset();
  }
});
