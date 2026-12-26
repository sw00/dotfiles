/**
 * memory.test.ts — vault-backed agent memory helpers (path resolution, journal
 * format, prompt-section bounds, recall search, append). Count pinned by check.sh.
 *
 *   node --experimental-strip-types --test lib/memory.test.ts
 */

import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import {
  MEMORY_MD_MAX,
  RULES_LINE,
  TAIL_LINES,
  appendJournal,
  formatJournalLine,
  formatMemorySection,
  journalPath,
  resolveVaultRoot,
  sanitizeHost,
  searchFiles,
} from "./memory.ts";

test("resolveVaultRoot picks the first existing candidate", () => {
  const exists = (p: string) => p === "/b";
  assert.equal(resolveVaultRoot(["/a", "/b", "/c"], exists), "/b");
});

test("resolveVaultRoot returns undefined when none exists", () => {
  assert.equal(resolveVaultRoot(["/a", "/b"], () => false), undefined);
});

test("resolveVaultRoot skips empty candidate strings", () => {
  assert.equal(resolveVaultRoot(["", "/b"], (p) => p === "/b"), "/b");
});

test("sanitizeHost lowercases and collapses non-alnum runs", () => {
  assert.equal(sanitizeHost("My.Host_1"), "my-host-1");
});

test("sanitizeHost strips leading and trailing dashes", () => {
  assert.equal(sanitizeHost("--Laptop--"), "laptop");
});

test("sanitizeHost falls back to unknown when empty", () => {
  assert.equal(sanitizeHost("!!!"), "unknown");
});

test("journalPath builds agent/log/<host>/YYYY.MM.DD.md", () => {
  const d = new Date(2026, 11, 26, 9, 5);
  assert.equal(journalPath("/v", "x13yg2", d), "/v/agent/log/x13yg2/2026.12.26.md");
});

test("journalPath sanitizes the host segment", () => {
  const d = new Date(2026, 0, 2, 0, 0);
  assert.equal(journalPath("/v", "My.Host", d), "/v/agent/log/my-host/2026.01.02.md");
});

test("formatJournalLine prefixes HH:MM and collapses newlines", () => {
  const d = new Date(2026, 11, 26, 9, 5);
  assert.equal(formatJournalLine(d, "one\ntwo  three"), "09:05 one; two  three\n");
});

test("formatJournalLine pads single digits", () => {
  const d = new Date(2026, 0, 1, 0, 7);
  assert.equal(formatJournalLine(d, "x"), "00:07 x\n");
});

test("appendJournal creates nested dirs and appends in order", () => {
  const dir = mkdtempSync(join(tmpdir(), "mem-test-"));
  const p = join(dir, "agent", "log", "host", "2026.12.26.md");
  appendJournal(p, "a\n");
  appendJournal(p, "b\n");
  assert.equal(readFileSync(p, "utf8"), "a\nb\n");
});

test("appendJournal does not clobber an existing file", () => {
  const dir = mkdtempSync(join(tmpdir(), "mem-test-"));
  const p = join(dir, "j.md");
  writeFileSync(p, "old\n");
  appendJournal(p, "new\n");
  assert.equal(readFileSync(p, "utf8"), "old\nnew\n");
});

test("formatMemorySection includes RULES_LINE and host", () => {
  const out = formatMemorySection("pref: terse", "09:05 did a thing", "x13yg2");
  assert.ok(out.includes(RULES_LINE));
  assert.ok(out.includes("x13yg2"));
  assert.ok(out.includes("pref: terse"));
  assert.ok(out.includes("09:05 did a thing"));
});

test("formatMemorySection is deterministic for identical inputs", () => {
  const a = formatMemorySection("m\n", "l1\nl2", "h");
  const b = formatMemorySection("m\n", "l1\nl2", "h");
  assert.equal(a, b);
});

test("formatMemorySection truncates a long journal to TAIL_LINES + marker", () => {
  const lines = Array.from({ length: TAIL_LINES + 20 }, (_, i) => `line ${i}`);
  const out = formatMemorySection("", lines.join("\n"), "h");
  assert.ok(out.includes("…(older entries truncated)"));
  assert.ok(out.includes(`line ${lines.length - 1}`));
  assert.ok(!out.includes("line 0\n"));
});

test("formatMemorySection caps memory.md at MEMORY_MD_MAX lines + marker", () => {
  const lines = Array.from({ length: MEMORY_MD_MAX + 50 }, (_, i) => `fact ${i}`);
  const out = formatMemorySection(lines.join("\n"), "", "h");
  assert.ok(out.includes("fact 0"));
  assert.ok(out.includes(`fact ${MEMORY_MD_MAX - 1}`));
  assert.ok(!out.includes(`fact ${MEMORY_MD_MAX}`));
  assert.ok(out.includes("…(truncated)"));
});

test("formatMemorySection shows (empty) for empty inputs", () => {
  const out = formatMemorySection("", "", "h");
  assert.equal(out.split("(empty)").length - 1, 2);
});

test("searchFiles matches case-insensitively with 1-based line numbers", () => {
  const files = [{ path: "a.md", text: "hello\nWORLD\nworld again" }];
  const { matches, truncated } = searchFiles(files, "world");
  assert.equal(truncated, false);
  assert.deepEqual(matches, [
    { path: "a.md", line: 2, text: "WORLD" },
    { path: "a.md", line: 3, text: "world again" },
  ]);
});

test("searchFiles returns zero matches for empty or whitespace query", () => {
  const files = [{ path: "a.md", text: "hello world" }];
  assert.deepEqual(searchFiles(files, "").matches, []);
  assert.deepEqual(searchFiles(files, "   ").matches, []);
});

test("searchFiles caps at max and sets truncated", () => {
  const files = [{ path: "a.md", text: "x\nx\nx\nx\n" }];
  const { matches, truncated } = searchFiles(files, "x", 2);
  assert.equal(matches.length, 2);
  assert.equal(truncated, true);
});
