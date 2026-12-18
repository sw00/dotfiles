/**
 * Session-log table scanner — counts malformed GFM tables already produced in pi
 * session logs, with zero model calls. Run via ~/bin/table-scan after an
 * agents-update or when output looks off.
 *
 * Usage: table-scan [model-substring]   (e.g. table-scan deepseek)
 */

import { readdirSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join, relative } from "node:path";
import { scanTables, type TableDefect } from "./table-repair.ts";

const SESSIONS = join(homedir(), ".pi/agent/sessions");

interface SessionStat {
	file: string;
	tables: number;
	defects: TableDefect[];
}

function* logFiles(dir: string): Generator<string> {
	let entries: string[] = [];
	try {
		entries = readdirSync(dir);
	} catch {
		return;
	}
	for (const name of entries) {
		const full = join(dir, name);
		let st;
		try {
			st = statSync(full);
		} catch {
			continue;
		}
		if (st.isDirectory()) yield* logFiles(full);
		else if (name.endsWith(".jsonl")) yield full;
	}
}

function assistantText(message: { content?: unknown }): string {
	const content = message.content;
	if (typeof content === "string") return content;
	if (!Array.isArray(content)) return "";
	return content
		.map((block) => {
			if (!block || typeof block !== "object") return "";
			const b = block as { type?: string; text?: unknown };
			return b.type === "text" && typeof b.text === "string" ? b.text : "";
		})
		.join("");
}

const modelFilter = process.argv[2] ?? "";
const sessions: SessionStat[] = [];
const kinds: Record<string, number> = { "no-separator": 0, "col-mismatch": 0 };

for (const file of logFiles(SESSIONS)) {
	let text: string;
	try {
		text = readFileSync(file, "utf8");
	} catch {
		continue;
	}
	let tables = 0;
	const defects: TableDefect[] = [];
	for (const line of text.split("\n")) {
		if (!line.includes('"role":"assistant"') && !line.includes('"role": "assistant"')) continue;
		let entry: { type?: string; message?: { role?: string; model?: string; content?: unknown } };
		try {
			entry = JSON.parse(line);
		} catch {
			continue;
		}
		const message = entry.message;
		if (entry.type !== "message" || !message || message.role !== "assistant") continue;
		if (modelFilter && !String(message.model ?? "").includes(modelFilter)) continue;
		const body = assistantText(message);
		if (!body.includes("|")) continue;
		const result = scanTables(body);
		tables += result.tables;
		for (const defect of result.defects) {
			defects.push(defect);
			kinds[defect.kind]++;
		}
	}
	if (tables > 0) sessions.push({ file, tables, defects });
}

const totalTables = sessions.reduce((n, s) => n + s.tables, 0);
const totalDefects = sessions.reduce((n, s) => n + s.defects.length, 0);
const badSessions = sessions
	.filter((s) => s.defects.length > 0)
	.sort((a, b) => b.defects.length - a.defects.length);

console.log(
	"tables: %d  malformed: %d (%s%%)  kinds: no-separator=%d col-mismatch=%d",
	totalTables,
	totalDefects,
	totalTables ? ((100 * totalDefects) / totalTables).toFixed(2) : "0.00",
	kinds["no-separator"],
	kinds["col-mismatch"],
);
console.log(
	"sessions with tables: %d  sessions with defects: %d",
	sessions.length,
	badSessions.length,
);
for (const s of badSessions.slice(0, 10)) {
	console.log(
		"  %d/%d  %s",
		s.defects.length,
		s.tables,
		relative(SESSIONS, s.file),
	);
}
