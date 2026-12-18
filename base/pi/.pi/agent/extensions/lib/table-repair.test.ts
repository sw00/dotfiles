/**
 * Tests for ./table-repair.ts — the GFM table detector and repairer.
 *
 * What they encode (measured 2026-12-18): 33 of 1,339 logged deepseek tables
 * lacked the `|---|` separator row and 7 had an unescaped `|` inside a code
 * span. Both classes are mechanical; the repair is applied at message_end.
 *
 *   node --experimental-strip-types --test lib/table-repair.test.ts
 */

import assert from "node:assert/strict";
import { test } from "node:test";
import tableRepair from "../table-repair.ts";
import { escapeCodeSpanPipes, repairTables, scanTables, splitCells } from "./table-repair.ts";

test("splitCells keeps an escaped pipe inside one cell (unescaped in the cell value)", () => {
	assert.deepEqual(splitCells("| a | `x \\| y` |"), ["a", "`x | y`"]);
});

test("escapeCodeSpanPipes escapes pipes inside single- and double-backtick spans only", () => {
	assert.equal(escapeCodeSpanPipes("`grep -E 'a|b'` | plain | a"), "`grep -E 'a\\|b'` | plain | a");
	assert.equal(escapeCodeSpanPipes("``a | b``"), "``a \\| b``");
});

test("scanTables accepts a valid 2-column table", () => {
	const r = scanTables("| A | B |\n|---|---|\n| 1 | 2 |\n");
	assert.equal(r.tables, 1);
	assert.deepEqual(r.defects, []);
});

test("scanTables flags a header with no separator row", () => {
	const r = scanTables("| A | B |\n| 1 | 2 |\n| 3 | 4 |\n");
	assert.equal(r.tables, 1);
	assert.deepEqual(r.defects, [{ kind: "no-separator", line: 1, cols: 2 }]);
});

test("scanTables flags a row split by an unescaped pipe in a code span", () => {
	const r = scanTables("| Cmd | Note |\n|---|---|\n| `grep a|b` | x |\n");
	assert.deepEqual(r.defects, [{ kind: "col-mismatch", line: 3, cols: 2 }]);
});

test("scanTables ignores tables inside fenced code", () => {
	assert.equal(scanTables("```\n| A | B |\n| 1 | 2 |\n```\n").tables, 0);
	assert.equal(scanTables("~~~\n| A | B |\n| 1 | 2 |\n~~~\n").tables, 0);
});

test("repairTables inserts a separator row matching the header width", () => {
	assert.equal(
		repairTables("| A | B | C | D |\n| 1 | 2 | 3 | 4 |\n"),
		"| A | B | C | D |\n| --- | --- | --- | --- |\n| 1 | 2 | 3 | 4 |\n",
	);
});

test("repairTables escapes code-span pipes so the row keeps the header's width", () => {
	const fixed = repairTables("| A | B |\n|---|---|\n| `grep -E 'a|b'` | x |\n");
	assert.equal(fixed, "| A | B |\n|---|---|\n| `grep -E 'a\\|b'` | x |\n");
	assert.deepEqual(scanTables(fixed).defects, []);
});

test("repairTables leaves a valid table unchanged", () => {
	const s = "| A | B |\n| --- | --- |\n| 1 | 2 |\n";
	assert.equal(repairTables(s), s);
});

test("repairTables is idempotent and does not double-escape", () => {
	const once = repairTables("| A | B |\n| `a | b` | c |\n");
	assert.equal(repairTables(once), once);
	assert.equal(once, "| A | B |\n| --- | --- |\n| `a \\| b` | c |\n");
});

test("repairTables replaces a wrong-width separator row", () => {
	assert.equal(
		repairTables("| A | B |\n| --- |\n| 1 | 2 |\n"),
		"| A | B |\n| --- | --- |\n| 1 | 2 |\n",
	);
});

test("scanTables and repairTables ignore four-space and tab indented code", () => {
	const spaces = "    | A | B |\n    | 1 | 2 |\n";
	assert.equal(scanTables(spaces).tables, 0);
	assert.equal(repairTables(spaces), spaces);
	const tab = "\t| A | B |\n\t| 1 | 2 |\n";
	assert.equal(repairTables(tab), tab);
});

test("message_end handler repairs assistant text blocks and keeps the role", () => {
	const handlers: Array<(event: unknown) => unknown> = [];
	tableRepair({ on: (_name: string, handler: (event: unknown) => unknown) => handlers.push(handler) } as never);
	const message = { role: "assistant", content: [{ type: "text", text: "| A | B |\n| 1 | 2 |\n" }] };
	const result = handlers[0]({ type: "message_end", message }) as { message: { role: string; content: Array<{ text: string }> } };
	assert.equal(result.message.role, "assistant");
	assert.equal(result.message.content[0].text, "| A | B |\n| --- | --- |\n| 1 | 2 |\n");
});

test("message_end handler ignores non-assistant messages and unchanged text", () => {
	const handlers: Array<(event: unknown) => unknown> = [];
	tableRepair({ on: (_name: string, handler: (event: unknown) => unknown) => handlers.push(handler) } as never);
	assert.equal(handlers[0]({ type: "message_end", message: { role: "user", content: "| A | B |\n| 1 | 2 |\n" } }), undefined);
	assert.equal(handlers[0]({ type: "message_end", message: { role: "assistant", content: [{ type: "text", text: "| A | B |\n|---|---|\n| 1 | 2 |\n" }] } }), undefined);
});

test("repairTables leaves fenced code, prose and single pipe lines untouched", () => {
	const s = "a | b\n\n```\n| A | B |\n| 1 | 2 |\n```\n\n| lone |\n";
	assert.equal(repairTables(s), s);
});
