/**
 * memory — vault-backed memory shared across every pi session that sees the
 * synced Obsidian vault.
 *
 * remember(text): appends one line to today's journal of THIS host
 *   (agent/log/<host>/YYYY.MM.DD.md). One dir per host so two synced devices
 *   never write the same file; reads merge across hosts.
 * recall(query): case-insensitive grep over agent/ only (journals + memory.md,
 *   never the wider vault).
 * before_agent_start: injects a bounded `memory` system-prompt section —
 *   agent/memory.md head + the newest journal lines from all hosts — so a fresh
 *   session already knows what recent sessions recorded.
 *
 * Fail-safe: no vault at any candidate path means nothing registers; every IO
 * error is swallowed, so memory can never break a session. Vault root:
 * PI_MEMORY_VAULT, else ~/notebook, else ~/notes/primary.
 */

import { existsSync, readdirSync, readFileSync } from "node:fs";
import { homedir, hostname } from "node:os";
import { basename, join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import {
  appendJournal,
  formatJournalLine,
  formatMemorySection,
  journalPath,
  resolveVaultRoot,
  sanitizeHost,
  searchFiles,
} from "./lib/memory.ts";

const MAX_JOURNAL_FILES = 7;

export default function memory(pi: ExtensionAPI) {
  const home = homedir();
  const envVault = process.env.PI_MEMORY_VAULT?.trim();
  const vault =
    envVault ||
    resolveVaultRoot([join(home, "notebook"), join(home, "notes", "primary")], existsSync);
  if (!vault) return;

  const agentDir = join(vault, "agent");
  const logDir = join(agentDir, "log");
  const host = sanitizeHost(hostname());

  const readMemoryMd = (): string => {
    try {
      return readFileSync(join(agentDir, "memory.md"), "utf8");
    } catch {
      return "";
    }
  };

  /** Newest journal files across hosts, each line prefixed with its host. */
  const readJournalText = (): string => {
    const files: { host: string; name: string; path: string }[] = [];
    try {
      for (const h of readdirSync(logDir, { withFileTypes: true })) {
        if (!h.isDirectory()) continue;
        const dir = join(logDir, h.name);
        for (const f of readdirSync(dir)) {
          if (f.endsWith(".md")) files.push({ host: h.name, name: f, path: join(dir, f) });
        }
      }
    } catch {
      return "";
    }
    files.sort((a, b) => `${a.name}|${a.host}`.localeCompare(`${b.name}|${b.host}`));
    const lines: string[] = [];
    for (const f of files.slice(-MAX_JOURNAL_FILES)) {
      try {
        for (const line of readFileSync(f.path, "utf8").split("\n")) {
          const t = line.trim();
          if (t) lines.push(`[${f.host}] ${t}`);
        }
      } catch {
        // Unreadable journal file: skip it.
      }
    }
    return lines.join("\n");
  };

  /** Every .md under agent/, path relative to the vault. */
  const readAgentFiles = (): { path: string; text: string }[] => {
    const out: { path: string; text: string }[] = [];
    const walk = (dir: string) => {
      let entries;
      try {
        entries = readdirSync(dir, { withFileTypes: true });
      } catch {
        return;
      }
      for (const e of entries) {
        const p = join(dir, e.name);
        if (e.isDirectory()) walk(p);
        else if (e.name.endsWith(".md")) {
          try {
            out.push({ path: p.slice(vault.length + 1), text: readFileSync(p, "utf8") });
          } catch {
            // Unreadable file: skip it.
          }
        }
      }
    };
    walk(agentDir);
    return out;
  };

  pi.registerTool({
    name: "remember",
    label: "Remember",
    description: "Append one durable fact to the shared agent journal for this host",
    promptSnippet: "Append a durable fact to shared agent memory",
    promptGuidelines: [
      "Call remember when a session settles a durable fact, owner preference, or fix a future session would otherwise re-derive; one fact per call, no credentials, no verbatim work content.",
    ],
    parameters: Type.Object({
      text: Type.String({ description: "One short fact or outcome to keep" }),
    }),
    async execute(_id, params) {
      try {
        const now = new Date();
        const p = journalPath(vault, host, now);
        appendJournal(p, formatJournalLine(now, params.text));
        return { content: [{ type: "text" as const, text: `stored in ${p.slice(vault.length + 1)}` }] };
      } catch (e) {
        return { content: [{ type: "text" as const, text: `remember failed: ${e}` }] };
      }
    },
  });

  pi.registerTool({
    name: "recall",
    label: "Recall",
    description: "Search shared agent memory (journals and standing facts) for a query",
    promptSnippet: "Search shared agent memory (agent/)",
    promptGuidelines: [
      "Call recall with a few distinctive words, not a sentence, before re-investigating a problem a prior session may have diagnosed.",
    ],
    parameters: Type.Object({
      query: Type.String({ description: "Words to search for" }),
    }),
    async execute(_id, params) {
      try {
        const { matches, truncated } = searchFiles(readAgentFiles(), params.query ?? "");
        if (matches.length === 0) return { content: [{ type: "text" as const, text: "No matches." }] };
        const text = matches.map((m) => `${m.path}:${m.line} ${m.text}`).join("\n");
        return {
          content: [{ type: "text" as const, text: truncated ? `${text}\n…(truncated)` : text }],
        };
      } catch (e) {
        return { content: [{ type: "text" as const, text: `recall failed: ${e}` }] };
      }
    },
  });

  pi.on("before_agent_start", async (event) => {
    try {
      const sections = (event.systemPromptOptions.sections ??= {});
      sections.memory = formatMemorySection(readMemoryMd(), readJournalText(), host);
    } catch {
      // Memory is an aid; never fail a turn over it.
    }
  });
}
