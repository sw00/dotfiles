/**
 * GFM pipe-table scanning and repair.
 *
 * Basis (measured 2026-12-18 over 35k deepseek-v4.1-flash assistant messages):
 * 40 of 1,339 tables were malformed — 33 with no `|---|` separator row (header
 * followed straight by body rows, which GFM renders as plain text) and 7 with an
 * unescaped `|` inside a code span splitting a cell. Defects cluster in
 * sessions (up to 9/9 tables in one), so the repair is applied in output text:
 * an A/B of a one-line prompt rule showed no measurable effect.
 *
 * Pure functions only, no pi imports: tested by ./table-repair.test.ts and
 * shared with ~/bin/table-scan.
 */

export type TableDefectKind = "no-separator" | "col-mismatch";

export interface TableDefect {
	kind: TableDefectKind;
	/** 1-based line number of the header row (no-separator) or the bad row (col-mismatch). */
	line: number;
	/** Header cell count. */
	cols: number;
}

export interface TableScan {
	tables: number;
	defects: TableDefect[];
}

const ROW = /^\s*\|.*\|\s*$/;
const SEP = /^\s*:?-+:?\s*$/;
const FENCE = /^\s*(`{3,}|~{3,})/;
// Indented code blocks stay literal: a table needs no more than 3 spaces of indent.
const INDENTED = /^(?: {4}|\t)/;
const ESCAPED_PIPE = /\\\|/g;

/** Split one pipe-table row into trimmed cells; `\|` never splits. */
export function splitCells(line: string): string[] {
	let s = line.trim().replace(ESCAPED_PIPE, "\u0000");
	if (s.startsWith("|")) s = s.slice(1);
	if (s.endsWith("|")) s = s.slice(0, -1);
	return s.split("|").map((c) => c.replace(/\u0000/g, "|").trim());
}

function isSeparator(cells: string[]): boolean {
	return cells.length > 0 && cells.every((c) => SEP.test(c));
}

/** Escape unescaped `|` inside backtick code spans (a table cell cannot hold one raw). */
export function escapeCodeSpanPipes(line: string): string {
	let out = "";
	let i = 0;
	while (i < line.length) {
		if (line[i] !== "`") {
			out += line[i];
			i++;
			continue;
		}
		let run = 0;
		while (i + run < line.length && line[i + run] === "`") run++;
		let j = i + run;
		let close = -1;
		while (j < line.length) {
			if (line[j] !== "`") {
				j++;
				continue;
			}
			let k = 0;
			while (j + k < line.length && line[j + k] === "`") k++;
			if (k === run) {
				close = j;
				break;
			}
			j += k;
		}
		if (close === -1) {
			out += line.slice(i, i + run);
			i += run;
			continue;
		}
		const inner = line.slice(i + run, close);
		let fixed = "";
		for (let p = 0; p < inner.length; p++) {
			const c = inner[p];
			fixed += c === "|" && inner[p - 1] !== "\\" ? "\\|" : c;
		}
		out += "`".repeat(run) + fixed + "`".repeat(run);
		i = close + run;
	}
	return out;
}

/** Ranges [start, end] (inclusive, line indexes) of consecutive table-row lines outside fenced code. */
function blocksOf(lines: string[]): Array<[number, number]> {
	const blocks: Array<[number, number]> = [];
	let fence: string | null = null;
	let start = -1;
	for (let i = 0; i <= lines.length; i++) {
		const line = i < lines.length ? lines[i] : "";
		const indented = i < lines.length && INDENTED.test(line);
		const marker = i < lines.length && !indented ? FENCE.exec(line) : null;
		let inBlock = false;
		if (fence !== null) {
			if (marker && marker[1][0] === fence) fence = null;
		} else if (marker) {
			fence = marker[1][0];
		} else if (!indented) {
			inBlock = ROW.test(line);
		}
		if (inBlock && start === -1) start = i;
		if (!inBlock && start !== -1) {
			blocks.push([start, i - 1]);
			start = -1;
		}
	}
	return blocks;
}

/** Count tables and list their defects. Fenced code is ignored. */
export function scanTables(text: string): TableScan {
	const lines = text.split("\n");
	const defects: TableDefect[] = [];
	let tables = 0;
	for (const [start, end] of blocksOf(lines)) {
		if (end - start + 1 < 2) continue;
		const header = splitCells(lines[start]);
		if (isSeparator(header)) continue;
		tables++;
		const delimiter = splitCells(lines[start + 1]);
		if (!(isSeparator(delimiter) && delimiter.length === header.length)) {
			defects.push({ kind: "no-separator", line: start + 1, cols: header.length });
			continue;
		}
		for (let i = start + 2; i <= end; i++) {
			if (splitCells(lines[i]).length !== header.length) {
				defects.push({ kind: "col-mismatch", line: i + 1, cols: header.length });
				break;
			}
		}
	}
	return { tables, defects };
}

function repairBlock(block: string[]): string[] {
	if (block.length < 2) return block;
	const escaped = block.map(escapeCodeSpanPipes);
	const header = splitCells(escaped[0]);
	if (isSeparator(header)) return escaped;
	const delimiter = splitCells(escaped[1]);
	if (isSeparator(delimiter) && delimiter.length === header.length) return escaped;
	const separator = "| " + Array(header.length).fill("---").join(" | ") + " |";
	// A wrong-width separator is replaced; a body row directly after the header pushes it down.
	return isSeparator(delimiter)
		? [escaped[0], separator, ...escaped.slice(2)]
		: [escaped[0], separator, ...escaped.slice(1)];
}

/** Insert missing separator rows and escape code-span pipes in every GFM table. Idempotent. */
export function repairTables(text: string): string {
	const lines = text.split("\n");
	const out: string[] = [];
	let fence: string | null = null;
	let i = 0;
	while (i < lines.length) {
		const line = lines[i];
		if (INDENTED.test(line)) {
			out.push(line);
			i++;
			continue;
		}
		const marker = FENCE.exec(line);
		if (fence !== null) {
			if (marker && marker[1][0] === fence) fence = null;
			out.push(line);
			i++;
			continue;
		}
		if (marker) {
			fence = marker[1][0];
			out.push(line);
			i++;
			continue;
		}
		if (!ROW.test(line)) {
			out.push(line);
			i++;
			continue;
		}
		let j = i;
		while (j < lines.length && ROW.test(lines[j])) j++;
		// shortcut: two consecutive pipe-wrapped prose lines look like a header+body and get a separator, upgrade if that ever bites
		out.push(...repairBlock(lines.slice(i, j)));
		i = j;
	}
	return out.join("\n");
}
