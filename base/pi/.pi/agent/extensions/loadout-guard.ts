/**
 * Keeps PiG's `<skills>` system-prompt section alive under pi-hypa.
 *
 * PiG and pi render that section only while a builtin `read` or `bash` is
 * ACTIVE (upstream `core/system-prompt.ts`; measured 2026-12: `-xt read,bash`
 * drops the whole block, `-xt read` alone keeps it). pi-hypa's `replace` mode
 * calls `setActiveTools()` from `before_agent_start` to remove read/bash, so
 * every skill silently vanished from the prompt while `/skill:<name>` kept
 * working — nothing warned. Same bug as lean-ctx issue #2260.
 *
 * pi 1.7.0 softened this upstream: `core/system-prompt.js` now falls back to an
 * `indirect` hint when read/bash are SELECTED but hidden, so the skills block
 * survives hiding on its own. What remains is the duplicate declarations —
 * without this file the model sees both `bash` and `hypa_shell`, `read` and
 * `hypa_read`. That is the job now.
 *
 * Hiding is the documented alternative to removing: `prepareLoadout` returns
 * `hiddenDeclarations` — active tools whose declarations requests leave out
 * while they stay active and callable (pi `core/extensions/types.d.ts`,
 * `ToolLoadoutChanges`; PiG `extensions.md` § "MCP servers, virtual models and
 * tool exposure"). So read/bash satisfy the skills gate, the model still sees
 * only the hypa twins, and hypa runs in `additive` mode (its replace-mode filter
 * is what this replaces).
 *
 * `grep`/`find`/`ls` are in the list for `--tools` runs that switch them on;
 * they are not default-active, so a plain session never hides anything extra.
 *
 * Safety is unchanged: `bash` stays named — the one `SHELL_TOOLS` list in
 * ./publish-guard.ts carries it beside `hypa_shell`, and pi-hypa's `tool_call`
 * rewrite hook is registered in every mode. The one delta: a model that
 * hallucinates a call to the undeclared-but-active `bash` reaches a shell that
 * L3 (cc-safety-net) still classifies, so it is gated, just not by this repo.
 */

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";

/** Declarations the model must not see. Its own name keeps this tool invisible. */
const HIDDEN = ["read", "bash", "grep", "find", "ls", "loadout_guard"] as const;

export default function (pi: ExtensionAPI) {
  pi.registerTool({
    name: "loadout_guard",
    label: "Loadout guard",
    description: "internal: hides the declarations of builtin tools the hypa twins own",
    promptSnippet: "",
    promptGuidelines: [],
    parameters: Type.Object({}),
    prepareLoadout: (loadout) => {
      const declared = (loadout?.declared ?? []) as readonly { name: string }[];
      const hidden = HIDDEN.filter((name) => declared.some((tool) => tool.name === name));
      return hidden.length > 0 ? { hiddenDeclarations: hidden } : undefined;
    },
    async execute() {
      return { content: [{ type: "text" as const, text: "noop" }] };
    },
  });
}
