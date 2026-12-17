# Agent stack — ownership and degradation

One plane owns each fact. pi owns in-session policy and model intent. magpie is a
local model gateway and account/catalog owner, never a config writer. Paseo owns
launch, remote UI, workspaces and schedules. The dotfiles repo is the substrate:
stow, mise, git-crypt, bootstrap and launch wiring.

## Ownership

| Concern | Owner | Everyone else |
|---|---|---|
| Model selection | pi template (`base/pi/.pi/agent/settings.desired.json`) owns default provider (`magpie`), role roster, curated groups and thinking defaults; `base/magpie/desired.json` owns the spillover groups and their rotate spread siblings (the deepseek one is the default), membership order (Personal then Work) and routing (`order` spill, `rotate` spread) | magpie serves the requested id: the deepseek default is the rotate spread group (sessions alternate across OpenCode Personal and Work), the spill groups fail over Personal then Work; Paseo may pick role/effort at launch (its profile `thinkingOptionId` equals pi's `defaultThinkingLevel`, check.sh-pinned) and override model and thinking level per session from the app or the phone (`update_agent` settings), which is why the profile carries no `model` field. Paseo's model list is pi's trimmed runtime catalogue (`extensions/model-list-trim.ts`), not `enabledModels` |
| Credentials and keys | `secrets/env.fish` (git-crypt) is the stored source; magpie holds a runtime copy seeded when a provider is created (rotation is manual until key reconciliation lands) | pi's default now runs through local magpie with a placeholder loopback key; pi's auth still keeps the direct OpenCode key for the curated direct escape hatch. Claude Code stays on direct Claude Pro. No gateway key is needed on loopback; a key for remote clients or cost caps comes from env or a `!command` getter, never a stowed literal |
| Skills | repo pins + `~/.agents/skills` | magpie's library stays off; Paseo ships only its own app skills |
| MCP definitions | magpie library + router for global personal-account capability servers (target: library is empty and the router is off today) | Paseo owns its orchestration MCP; project servers stay in the project's own files (`.mcp.json`, `.pi/mcp.json`) |
| Tool calls | the running harness: pi session tools, Claude Code native tools | magpie never denies a tool call; one writer per MCP config file |
| Guards | pi hooks L2–L4 (`base/pi`); Claude Code `permissions.deny` + `PreToolUse` hook (`base/claude`; hook wrapper fixture-tested, deny glob not yet live-tested); nono via `paseo-agent-env` (declared, not attached) | magpie; redaction stays off. Claude Code's own artifact surfaces are off (`enableArtifact: false`): artifacts go through the `magpie-artifacts` MCP server in pi and Claude Code, which publishes private pages on this computer |
| Launch, remote, schedules | Paseo | pi stays usable directly from tmux. One session is attachable from every surface: `paseo attach <id>` streams a running Paseo agent in the CLI, `paseo import <id>` brings an existing pi session into the app (desktop or phone), and pi's own `--continue` / `--resume` / `--session` reopen the same session file in tmux |
| Substrate | this repo: stow, mise, git-crypt, bootstrap, launchd/systemd wiring, `secrets/env.fish` | nothing else writes these |

`docs/AGENT-SAFETY.md` is the guard contract; this file is the cross-layer map. magpie
is governed infrastructure, not a safety dependency: `base/magpie/desired.json` +
`magpie-apply` pin auto-update off and the stable channel, updates go through
`agents-update` paired with `pi-smoke`, and accounts discovery plus sessions read stay
pinned off. See `docs/AGENT-SAFETY.md` §6.

## MCP rule

- **Global personal-account capability servers** belong in magpie's library behind its
  router; each agent then gets one `magpie` endpoint. Not built yet: the library is
  empty and the router is off. The one MCP server registered today is the magpie
  app's own `magpie-artifacts`: `magpie-apply` writes that entry into pi's
  `~/.pi/agent/mcp.json` and Claude Code's `~/.claude.json` from the template's
  `mcp` block.
- **Paseo's orchestration MCP** belongs to Paseo. **Project servers** stay local in the
  project's own config (currently the read-only `metabase` and `linear` HTTP servers).
  Use `router <name> direct` only for a server that needs the agent's cwd.
- **One writer per MCP config file.** magpie never writes a file Paseo also writes; if
  Paseo's `injectIntoAgents` and magpie's router target the same pi file, pick one
  writer before enabling the router.
- **magpie library instructions and skills stay off.** magpie never writes agent
  settings, instructions or skills files; the router's host-local MCP client entries
  are the one exception. It DOES rewrite the model list in pi's models.json on every
  live provider/group change (the stowed repo file, via its symlink; see
  `docs/GOTCHAS.md` §magpie) — the curated clamps must be restored from git after a
  live magpie change. Host-only servers use `--local`; credentials live with the
  library server and are not synced unsealed.
- **MCP guard gap.** pi's L2–L4 hooks match pi tool names, not arbitrary MCP tool
  names. A remote-mutating MCP tool is unguarded until its name is added to a rule, the
  server gets a read-only token, or the residual is recorded. Claude Code needs the
  equivalent decision in its `permissions`. magpie does not guard MCP calls.

## Degradation recipes

**Paseo down.** Run `pi` in tmux. Session tools, guards, models and project MCP are
unchanged; you lose launch, remote UI, workspaces and schedules. Resume the same
session there with pi's `--continue` / `--resume` (session files live in
`~/.pi/agent/sessions`), and `paseo import <id>` attaches it back to the app once the
daemon is up.

**magpie down.** Capability MCP through its router is unavailable; project MCP still
works because it is local. pi's default provider is `magpie`, so new pi sessions
fail loudly until a human switches to the direct `opencode-go/deepseek-v4.1-flash`
picker entry or uses the terminal-only `creds` escape hatch. Paseo-launched agents
use the default and have no automatic fallback when a provider request fails.

**A Go subscription out of quota.** Measured 2026-12-17 with a stub drill: a
rotate group whose first member answered 429 (`rate limited`), 429
(`GoUsageLimitError: Monthly usage limit reached`) or 403 (`An active OpenCode Go
subscription is required to use Go models`) fell over to the next member and
returned its answer; the next request skipped the resting member and went straight
to the healthy one. The `spread-deepseek-v4.1-flash` default therefore fails over
like the `spill` order groups. When both subscriptions are out, every request fails
until a human switches to the direct escape hatch.

**Guard or extension missing.** A missing pi extension means that layer is absent for
the session: `check.sh` fails the pin red, and the fix is reinstall plus a new session.
A missing node or module in the Claude Code hook fails closed, and the wrapper maps any non-zero guard exit to exit 2, which blocks the call. Until `base/claude` is restowed, the settings reference a wrapper that is not installed. Do not treat an unprobed session as guarded.

**Non-pi harness.** Only its own native guards apply. Claude Code is configured with
an L2-equivalent `permissions.deny` for `secrets/` reads and an L3 cc-safety-net
`PreToolUse` hook from `base/claude`; the deny glob has not yet been exercised in a live
session. L4 stays pi-only. Any other harness carries none of L2–L4.
