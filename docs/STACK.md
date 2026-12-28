# Agent stack — ownership and degradation

One plane owns each fact. pi owns in-session policy and model intent. magpie is a
local model gateway and account/catalog owner; the files it does write, and what catches
each write, are in `base/magpie/README.md`. Paseo owns
launch, remote UI, workspaces and schedules. The dotfiles repo is the substrate:
stow, mise, git-crypt, bootstrap and launch wiring.

## Ownership

| Concern | Owner | Everyone else |
|---|---|---|
| Model selection | pi template (`base/pi/.pi/agent/settings.desired.json`) owns default provider (`magpie`), role roster, curated groups and thinking defaults; `base/magpie/desired.json` owns the five semantic route groups `group/<model>` (pi's and Paseo's defaults and manual picks), membership order (Personal then Work) and routing (`rotate`); a bare host overlay `hosts/<host>/magpie.desired.json` may replace whole top-level keys, and `hosts/x13yg2/magpie.desired.json` and `hosts/x1eg2/magpie.desired.json` are Personal-only (exclude OpenCode Go Work and all team LLM providers) | magpie serves the requested id: the deepseek default is `group/deepseek-v4.1-flash` (sessions alternate across OpenCode Personal and Work; x13yg2's and x1eg2's one-member groups stay on Personal), and every group fails over to the other subscription on a 429/403; Paseo may pick role/effort at launch (its profile `thinkingOptionId` equals pi's `defaultThinkingLevel`, check.sh-pinned) and override model and thinking level per session from the app or the phone (`update_agent` settings), which is why the profile carries no `model` field. Paseo's model list is pi's trimmed runtime catalogue (`extensions/model-list-trim.ts`), not `enabledModels` |
| Credentials and keys | `secrets/env.fish` (git-crypt) is the stored source; magpie holds a runtime copy seeded when a provider is created (rotation is manual until key reconciliation lands) | pi's default now runs through local magpie with a placeholder loopback key; pi holds no direct OpenCode Go credential (logged out, no direct provider in `models.json`), so magpie is the only Go route until a real quota/value change makes one necessary. Claude Code stays on direct Claude Pro; the claude-bridge pick is the manual route that does not need magpie. No gateway key is needed on loopback; a key for remote clients or cost caps comes from env or a `!command` getter, never a stowed literal |
| Skills | repo pins + `~/.agents/skills` | magpie's library stays off; Paseo ships only its own app skills |
| MCP definitions | `magpie-apply` from `base/magpie/desired.json`'s `mcp` block owns the global personal entries in pi (`~/.pi/agent/mcp.json`) and Claude Code (`~/.claude.json`); magpie's library owns only clients dotfiles does not manage (Claude Desktop, Claude-3p, Cline CLI, Copilot CLI) and ticks no agent dotfiles owns | Paseo owns its orchestration MCP (session-injected); project servers stay in the project's own files (`.mcp.json`, `.pi/mcp.json`), rendered by workbench; the MCP router is off by decision (§MCP rule) |
| Tool calls | the running harness: pi session tools, Claude Code native tools | magpie never denies a tool call; one writer per MCP config file |
| Guards | pi hooks L2–L4 (`base/pi`); Claude Code `permissions.deny` + `PreToolUse` hook (`base/claude`; hook wrapper fixture-tested, deny glob not yet live-tested); nono via `paseo-agent-env` (declared, not attached) | magpie; redaction stays off. Claude Code's own artifact surfaces are off (`enableArtifact: false`): artifacts go through the `magpie-artifacts` MCP server in pi and Claude Code, which publishes private pages on this computer |
| Launch, remote, schedules | Paseo | pi stays usable directly from tmux. One session is attachable from every surface: `paseo attach <id>` streams a running Paseo agent in the CLI, `paseo import <id>` brings an existing pi session into the app (desktop or phone), and pi's own `--continue` / `--resume` / `--session` reopen the same session file in tmux. Linux/WSL topology: the daemon runs as a systemd --user unit (`os/linux/paseo`, stowed on native Linux and WSL), its CLI comes from mise (`npm:@getpaseo/cli`, linux only; macOS uses the app-bundled CLI). WSL uses the loopback-only `os/wsl/paseo` config (`127.0.0.1:6768`, relay off) for the Windows client via WSL2 localhost forwarding; x13yg2 and x1eg2 use `hosts/<host>/paseo` (loopback plus their MagicDNS tailnet name) and bootstrap installs the pinned self-updating desktop `.deb` (`os/linux/paseo-desktop` stows its settings). Host connections are one-time steps (`paseo host add` + Settings → Hosts → Add host; `docs/GOTCHAS.md`). Windows desktop settings come from `os/wsl/windows/paseo/desktop-settings.json` via `os/wsl/up.sh` (built-in daemon disabled) |
| Substrate | this repo: stow, mise, git-crypt, bootstrap, launchd/systemd wiring, `secrets/env.fish` | nothing else writes these |

`docs/AGENT-SAFETY.md` is the guard contract; this file is the cross-layer map. magpie
is governed infrastructure, not a safety dependency: `base/magpie/desired.json` +
`magpie-apply` pin auto-update off and the stable channel, updates go through
`agents-update` paired with `pi-smoke`, and accounts discovery plus sessions read stay
pinned off. See `docs/AGENT-SAFETY.md` §6.

## MCP rule

- **Global personal-account servers** for pi and Claude Code are written by `magpie-apply`
  from the template's `mcp` block: one owner, drift-checked with `-n`, sandbox-tested.
  Today that is the magpie app's own `magpie-artifacts` and `magpie-browser` stdio
  servers. magpie's library is the owner only for clients dotfiles does not manage —
  Claude Desktop, its `Claude-3p` sibling, the Cline CLI and the Copilot CLI — and its
  records tick only those clients; `check.sh` fails when a record names `pi` or `claude`,
  because the library cannot express pi's per-server `toolExposure` and a tick there is a
  second writer on a file `magpie-apply` owns.
- **The router stays off, by decision.** `magpie library mcp router on` would give each
  agent one `magpie` endpoint. It loses pi's per-server `toolExposure` (the library record
  has no field for it), costs Claude Code and pi rules their `mcp__<server>__<tool>` names,
  moves headers and OAuth sign-ins into magpie files neither L2 nor L3 denies, makes
  magpie-down an all-MCP outage, and can carry no team server (teammates do not run
  magpie). Revisit only if three or more shared personal servers exist; a server that
  reads its project from its cwd needs `router <name> direct`.
- **Paseo's orchestration MCP** belongs to Paseo: session-injected, no file, so it conflicts
  with nothing. **Project servers** stay local in the project's own config (the read-only
  `metabase` and `linear` HTTP servers in workbench). pi reads its project MCP from the
  directory it starts in, never from an ancestor — which is why workbench links
  `.pi/mcp.json` per repo and the `wt` pre-start hook links it into each worktree.
  Claude Code, in contrast, does read an ancestor `.mcp.json`.
- **One writer per MCP config file.** magpie never writes a file Paseo also writes, and the
  library ticks no agent dotfiles owns.
- **Adhoc MCP connectors are accepted; standard workflows are not.** claude.ai account
  connectors (Linear, Grafana Cloud, Gmail, Drive, Calendar, Notion) arrive in Claude Code
  as unguarded `mcp__claude_ai_*` tools with write capability and no deny. Accepted
  2026-12-17 for spontaneous, interactive work on the owner's own behalf: a connector
  authenticates as the person and carries none of the script discipline, so a ticket,
  release or live-infra read that the workbench owns goes through its skills, wrappers and
  guards, never the connector.
- **magpie library instructions and skills stay off**, and `~/.agents/skills` keeps owning
  skills. magpie is not a passive endpoint: it rewrites pi's `models.json` through the stow
  symlink on a live provider/group change (clamped by `check.sh`; see `docs/GOTCHAS.md`
  §magpie), set pi's `model` from its Agents page, and wrote `~/.claude/settings.json`
  through its symlink once (2026-12-17). `base/magpie/README.md` carries the writes/catches
  table; never run `magpie pi <model>`, `magpie use`, `magpie <agent> disconnect` or
  `magpie uninstall` against pi. Host-only library servers use `--local`; credentials live
  with the library server and are not synced unsealed.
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
fail loudly until a human switches to a `claude-bridge/*` pick, which drives
Claude Code directly. Paseo-launched agents
use the default and have no automatic fallback when a provider request fails.

**A Paseo agent in a `~/.paseo/worktrees` worktree.** The launcher scopes credentials to the
directory the session starts in, so that worktree gets no `.envrc` scope: no team keys, no
team MCP, no deny rules. It fails loudly at the first wrapper call. Team work runs in a
`wt` workstream at `<repo>/__worktrees/<branch>` — under the workspace `.envrc`, with the
team harness files linked in by the `pre-start` hook — opened in Paseo as a local
workspace on that directory.

**A Go subscription out of quota.** Measured 2026-12-17 with a stub drill: a
rotate group whose first member answered 429 (`rate limited`), 429
(`GoUsageLimitError: Monthly usage limit reached`) or 403 (`An active OpenCode Go
subscription is required to use Go models`) fell over to the next member and
returned its answer; the next request skipped the resting member and went straight
to the healthy one. Every `group/<model>` default therefore fails over the same
way. When both subscriptions are out, every request fails until a human switches
to a `claude-bridge/*` pick.

**Guard or extension missing.** A missing pi extension means that layer is absent for
the session: `check.sh` fails the pin red, and the fix is reinstall plus a new session.
A missing node or module in the Claude Code hook fails closed, and the wrapper maps any non-zero guard exit to exit 2, which blocks the call. Until `base/claude` is restowed, the settings reference a wrapper that is not installed. Do not treat an unprobed session as guarded.

**Non-pi harness.** Only its own native guards apply. Claude Code is configured with
an L2-equivalent `permissions.deny` for `secrets/` reads and an L3 cc-safety-net
`PreToolUse` hook from `base/claude`; the deny glob has not yet been exercised in a live
session. L4 stays pi-only. Any other harness carries none of L2–L4.
