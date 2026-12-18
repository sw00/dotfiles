/**
 * Table Repair Extension
 *
 * Rewrites GFM pipe tables in a finalized assistant message: inserts the
 * `|---|` separator row when a header is followed straight by body rows, and
 * escapes `|` inside code spans so a cell like `grep -E 'a|b'` doesn't split.
 *
 * Measured cause (2026-12-18): 40 of 1,339 deepseek-v4.1-flash tables in logged
 * sessions were malformed (33 no-separator, 7 col-mismatch), clustered in
 * sessions (up to 9/9 tables in one). A deterministic fix costs zero model
 * tokens; the one-line prompt rule A/B showed no measurable effect.
 */

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { repairTables } from "./lib/table-repair.ts";

export default function tableRepair(pi: ExtensionAPI): void {
	pi.on("message_end", (event) => {
		const message = event.message as { role?: string; content?: unknown };
		if (message.role !== "assistant") return;
		if (typeof message.content === "string") {
			const fixed = repairTables(message.content);
			return fixed === message.content
				? undefined
				: { message: { ...message, content: fixed } as typeof event.message };
		}
		if (!Array.isArray(message.content)) return;
		let changed = false;
		const content = message.content.map((block) => {
			if (!block || typeof block !== "object") return block;
			const textBlock = block as { type?: string; text?: unknown };
			if (textBlock.type !== "text" || typeof textBlock.text !== "string") return block;
			const fixed = repairTables(textBlock.text);
			if (fixed === textBlock.text) return block;
			changed = true;
			return { ...textBlock, text: fixed };
		});
		return changed
			? { message: { ...message, content } as typeof event.message }
			: undefined;
	});
}
