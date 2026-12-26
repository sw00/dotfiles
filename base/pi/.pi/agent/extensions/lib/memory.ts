/**
 * memory.ts — pure helpers for the vault-backed agent memory (remember/recall).
 *
 * Store: <vault>/agent/memory.md (standing facts, owner-curated, read-only to the
 * agent) and <vault>/agent/log/<host>/YYYY.MM.DD.md (append-only, one dir per
 * host so two synced devices never write the same file; reads merge across
 * hosts). The vault syncs plaintext to every device, so RULES_LINE rides the
 * injected prompt section as the privacy reminder.
 */

import { appendFileSync, mkdirSync } from "node:fs";
import { dirname } from "node:path";

/** Journal lines shown in the injected prompt section. */
export const TAIL_LINES = 15;
/** Head of agent/memory.md shown in the injected prompt section. */
export const MEMORY_MD_MAX = 150;
export const RULES_LINE =
  "Never store verbatim work content, client names, or credentials in memory files — summarize work items instead; these files sync to every device.";

/** First candidate path that exists, else undefined. */
export function resolveVaultRoot(
  candidates: readonly string[],
  exists: (p: string) => boolean,
): string | undefined {
  for (const c of candidates) {
    if (c && exists(c)) return c;
  }
  return undefined;
}

/** Lowercase, non-alnum runs collapsed to "-"; empty becomes "unknown". */
export function sanitizeHost(host: string): string {
  const s = host
    .toLowerCase()
    .replace(/[^a-z0-9-]+/g, "-")
    .replace(/^-+|-+$/g, "");
  return s || "unknown";
}

/** <vault>/agent/log/<host>/YYYY.MM.DD.md (local date). */
export function journalPath(vault: string, host: string, date: Date): string {
  const y = date.getFullYear();
  const m = String(date.getMonth() + 1).padStart(2, "0");
  const d = String(date.getDate()).padStart(2, "0");
  return `${vault}/agent/log/${sanitizeHost(host)}/${y}.${m}.${d}.md`;
}

/** "HH:MM text\n" with newlines collapsed to "; ". */
export function formatJournalLine(date: Date, text: string): string {
  const hh = String(date.getHours()).padStart(2, "0");
  const mm = String(date.getMinutes()).padStart(2, "0");
  const flat = text.replace(/\s*\n\s*/g, "; ").trim();
  return `${hh}:${mm} ${flat}\n`;
}

/** mkdir -p the parent, then append one line. */
export function appendJournal(path: string, line: string): void {
  mkdirSync(dirname(path), { recursive: true });
  appendFileSync(path, line);
}

function nonEmptyLines(text: string): string[] {
  return text
    .split("\n")
    .map((l) => l.trimEnd())
    .filter((l) => l.length > 0);
}

/**
 * Deterministic prompt section: memory.md head (first MEMORY_MD_MAX lines) plus
 * the last TAIL_LINES journal lines, always ending with RULES_LINE.
 */
export function formatMemorySection(
  memoryMd: string,
  journalText: string,
  host: string,
): string {
  const mem = nonEmptyLines(memoryMd);
  const memShown = mem.slice(0, MEMORY_MD_MAX);
  const j = nonEmptyLines(journalText);
  const jShown = j.slice(-TAIL_LINES);

  const out: string[] = [`Agent memory (host: ${host})`, "", "Standing memory (agent/memory.md):"];
  if (memShown.length === 0) out.push("(empty)");
  else {
    out.push(...memShown);
    if (mem.length > MEMORY_MD_MAX) out.push("…(truncated)");
  }
  out.push("", "Recent journal:");
  if (jShown.length === 0) out.push("(empty)");
  else {
    if (j.length > TAIL_LINES) out.push("…(older entries truncated)");
    out.push(...jShown);
  }
  out.push("", RULES_LINE);
  return out.join("\n");
}

export interface MemoryMatch {
  path: string;
  line: number;
  text: string;
}

/** Case-insensitive substring search, line by line, capped at max matches. */
export function searchFiles(
  files: readonly { path: string; text: string }[],
  query: string,
  max = 40,
): { matches: MemoryMatch[]; truncated: boolean } {
  const q = query.trim().toLowerCase();
  if (!q) return { matches: [], truncated: false };
  const matches: MemoryMatch[] = [];
  let truncated = false;
  outer: for (const f of files) {
    const lines = f.text.split("\n");
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].toLowerCase().includes(q)) {
        if (matches.length >= max) {
          truncated = true;
          break outer;
        }
        matches.push({ path: f.path, line: i + 1, text: lines[i].trim() });
      }
    }
  }
  return { matches, truncated };
}
