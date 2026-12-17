/**
 * Secret-path guard — L2's surviving half.
 *
 * The infra write gate that used to live here (aws/az/gcloud/kubectl/terraform,
 * locked/armed, with its own verb tables and a script-body walker) was deleted
 * 2026-12. cc-safety-net's rulebooks now fire on `hypa_shell` itself and read a
 * script body, so those tables were a second implementation of the same policy —
 * and the one that had to be kept in step by hand. Measured before deleting:
 * `terraform destroy`, `aws s3 rm s3://…`, `gcloud projects delete` and
 * `sh /tmp/probeA.sh` all block through the pi adapter, on `hypa_shell` as on `bash`.
 *
 * What L3 cannot express is "denied, not approvable": an unreadable credential
 * store is not something a human should be able to approve into the transcript, and
 * L3's rules are themselves agent-editable. So this gate stays, on the FILE tools
 * rather than the shell — no mode, no confirm (docs/AGENT-SAFETY.md §2 L2, §2.1a).
 * It denies a `secrets/` directory and magpie's `~/.config/magpie/providers.json`
 * (plus `.bak`); the shell copies of both stores are L3's policy instead.
 *
 * It is blind to shell commands by design: shell access to a credential file is L3's
 * business, and this repo's own scanners run `grep secrets/leak-patterns`.
 *
 * It stays under `optional/` so a downstream appliance still opts out of it by
 * deleting one directory.
 */

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { secretPathBlock } from "../lib/secret-paths.ts";

export default function (pi: ExtensionAPI) {
  // A call the predicate cannot resolve blocks (fail closed); a file tool with no
  // path is not this check's business and passes through.
  pi.on("tool_call", async (event, ctx) => secretPathBlock(event.toolName, event.input, ctx.cwd) ?? undefined);
}
