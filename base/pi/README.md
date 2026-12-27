# pi coding agent config

Minimal model roster for the [pi](https://pi.dev) coding agent: each model
has a distinct role; escalation is driven by uncertainty, not failure counters.
A read-only posture is one flag (`pi-check`). Stows to `~/.pi/`.

## Harness roles

Terminal and Paseo run agentic coding work; Claude Desktop is the frontier
advisor for strategy, design and Workspace/Notion productivity; Jan is local
conversational pairing — advice, quick research, design sparring, cheatsheets.

## Installation

pi installs itself with its **own managed installer** — deliberately not via
mise (the dotfiles' normal tool route):

```bash
curl -fsSL https://pi.dev/install.sh | sh                  # macOS / Linux / WSL
powershell -c "irm https://pi.dev/install.ps1 | iex"       # Windows (npm/pnpm only)
```

`ensure_pi()` in `bootstrap.sh` runs this (skipped when a managed install is
already live). The layout: entrypoint `~/.local/bin/pi` → launcher
`~/.pi/agent/bin/pi`, which exports `PI_MANAGED_INSTALL_ROOT` and execs
`~/.pi/agent/install/releases/<version>/node_modules/.bin/pi`.

Why the exception:

- **Only this layout self-updates.** pi classifies its install by path; an
aqua-extracted binary is `unknown` and a mise/npm copy is not under the global
npm root it computes, so `pi update --self` refuses with *"cannot self-update
this installation"*. With the managed root exported, `pi update` (and `--self`)
work.
- **mise cannot drive the version either.** It re-resolves `latest` only when
`mise upgrade` runs — this host sat on 0.80.10 while upstream reached 1.2.0 —
and its install dir precedes `~/.local/bin` on PATH, silently shadowing the
managed entrypoint. That combination is what produces "moved pi to a managed
installation and it can't self-update".
- **Trade-off accepted:** the installer passes npm's `--min-release-age=0`
(dependency graph pinned by npm-shrinkwrap), so there is no release-age soak
window as mise's own gate would give. `pi update` is manual; that is the
control.

Never re-add `pi` to `~/.config/mise/config.toml` — `check.sh` fails if it
reappears, or if `pi` resolves back into the mise tree. Removing the entry is
not enough on a host that already had pi installed: `mise uninstall pi` leaves
a stale shim at `~/.local/share/mise/shims/pi`, which keeps mise first on PATH
(and errors outright if `~/.local/bin` leaves PATH). `ensure_pi()` deletes that
shim and prunes the stale install dir; `check.sh` asserts both are gone.

`ensure_pi()` installs but never upgrades: a host that is already self-managed is
skipped, because an upgrade swaps the harness under the prompts this repo ships
and has to be paired with the smoke eval that only a human can judge. Upgrades
are therefore deliberate — `agents-update` (in `base/fish`) runs
`pi update --self` and `claude update`, then reports whether pi's version moved
and, when it did, points at `pi-smoke.sh` and `docs/PROMPT-EVAL.md` (see Tests).
Nothing needs re-vendoring: the subagent extension loads pi's own example from
the active release at load time.

## Variants (`pi-use`)

`~/local/bin/pi` is a symlink, and `pi-use` (stowed from
`base/pi/.local/bin/pi-use`) is what moves it. Every variant reads the same
config only where the table says so.

For `pig` the link names **`pi-pig`**, a launcher rather than the binary: shared mode
(`PIG_USE_PI_DIRS=1`) has to be set at exec, and a fish-only export left bash, cron,
launchd and the Paseo daemon launching PiG unshared. The launcher resolves the binary
through mise — never a bare `pig` on PATH, which could be the other Go rewrite. `pi` and
`bolt` keep linking their real binaries, because their self-updaters classify anything
else as an unknown install.

| command | runs | config | extensions |
| --- | --- | --- | --- |
| `pi-use bolt` | pi-bolt 1.0.9 — pi 1.4.0 compiled AOT — **the default** | `~/.pi/agent` | all, via jiti in JSC's interpreter (runtime-verified) |
| `pi-use pi` | upstream managed install | `~/.pi/agent` | all — the rollback path and the zero-lag option |
| `pi-use pig` | PiG 0.9.0 (pi 1.7.0) — the same Pi, in Go (via the `pi-pig` launcher) | `~/.pi/agent` | all — PiG implements Pi's extension model (process-hosted TS) |

`pi-use status` reports the link, the variant and what is actually running, and
fails on drift (a recorded choice that the symlink no longer honours). A flip is
fully reversible: it changes one symlink and one state file, nothing else.

**bolt is the default because parity plus footprint beat version-freshness.**
It shares `~/.pi/agent` byte-for-byte (settings, auth, trust, models, skills,
sessions), so the whole extension stack — `secret-path-guard`, `subagent`,
`publish-guard`, `usage`, `hypa`, web access, the Claude bridge — loads exactly as
under pi, and no per-variant provisioning exists. It reports `1.4.0 (Pi-Bolt
1.0.9, …)`: one minor behind upstream, which is the price. `agents-update`
updates it in place (`pi update --self` rewrites `~/.pi-bolt`); npm installs
cannot self-update and must run npm themselves. Rollback is `pi-use pi`, and
`pi-bolt update --rollback` exists for the bolt tree itself.

Rules that follow from the table:

- **A flip is a harness swap.** Sessions written by another variant live in the
  same tree but may not resume cleanly across the 1.4.0/1.5.0 gap — resume under
  the variant that wrote the session, and treat a flip (or a pi-bolt rebase) as
  owing the `pi-smoke.sh` pass.
- **`usage` comes from its package on both pi variants, and bolt's compiled-in copy
  is switched off.** bolt ships a `usage` extension of its own while
  `@tmustier/pi-usage-extension` registers the same `/usage`, so bolt skipped its
  builtin and warned on every start. The package is canonical — it is the only
  copy that exists under `pi-use pi`, and it is versioned and updated with the
  rest — so the settings template carries `"extensions": ["-builtin:usage"]`.
  Under bolt the behaviour is unchanged (the builtin was already the one that
  stepped aside); the line makes the choice explicit and silences the warning.
  Upstream pi ignores an unknown `-builtin:<name>` (measured: a `-p` run with the
  key present warns nothing and the stack loads), so the one shared settings file
  is right on both. The cost: no automatic fallback — drop the package and
  `/usage` goes away under bolt instead of falling back to the builtin. And
  `extensions` is *template-owned* like every key but `packages`: a toggle made in
  `pi-bolt config` is reverted by the next `pi-settings-apply`, so template first.
  A bolt upgrade can compile in more extensions; check the compiled-in list in
  `pi-bolt doctor` rather than waiting for a name collision to warn.
- **`pi-use pig` is PiG (MichaelKinsy/PiG, pi-in-go.dev), and it is a drop-in
  only through the shared-tree switch.** PiG is Pi reimplemented in Go: same CLI,
  same settings/auth/session formats, and Pi's *full* extension model, with TS
  extensions hosted in a Node child process (≥ 22.13) — so this repo's stack
  loads under it unchanged, because it ships Pi-API extensions and npm packages
  only and no PiG-only feature. With **`PIG_USE_PI_DIRS=1`** — the exact value
  `1`, nothing else — PiG reads `~/.pi/agent` and the project `.pi/` under Pi's
  own lock protocol: **one settings, trust, auth and session store**, so a flip
  re-asks nothing and a rollback is `pi-use pi` (one symlink, no migration). Any
  other value (unset, `0`, `true`) leaves it on `~/.pig/agent`, a second,
  unseeded tree — which is why `set_pig` refuses to flip without `1`. The
  variable lives in `conf.d/pig.fish`, never in settings: settings are shared, so
  a value written there would follow you back into upstream pi. **`~/.pig` is
  PiG's SDK/Piglet cache only** — never stow it, never merge it into
  `~/.pi/agent`, never delete it as "duplicate config". PiG is provisioned by
  mise (`github:MichaelKinsy/PiG`, pinned) and moves with `mise upgrade`; it has no
  self-update, so `agents-update` bumps the pin rather than calling
  `pi update --self`. **PiG never writes the settings template** — the template
  is intent and is pushed with `pi-settings-apply`, exactly as on the other
  variants.
- **"pig" here never means `ZoroSpace/pig`, the other Go rewrite.** That binary
  has **no extension system** at all (`-e file.ts` validates the path, then runs
  nothing), so flipping to it silently dropped `secret-path-guard` (the secrets/
  file gate), `subagent`, `publish-guard`, `usage`, `hypa`, web search and the
  Claude bridge, and it kept its own unseeded `~/.pig/agent` trust store that
  could not even prompt. It is not provisioned, and `check.sh` tombstones it.
  Ask for PiG's own version surface: `pig version` prints `pig: X.Y.Z` and
  `upstream pi: X.Y.Z`, the Pi base it implements, which ZoroSpace has no
  equivalent of. The older banner discriminator (`env -u PIG_VERSION_FORMAT pig
  --version`: `<pig>+<pi>` vs a bare `1.5.0`) died in PiG 0.9, which prints a
  bare version too. `pi-use pig` accepts the banner **or** the `upstream pi:`
  line, so the impostor still cannot be flipped into place.

## Project trust

A trust store is a flat `{"<canonical abs path>": true|false}`. Resolution walks
**up** from the cwd to the nearest key (`findNearestTrustEntry`), so a **prefix**
entry trusts every repo beneath it — present and future. That is why the checkout
roots are stored as roots, never enumerated per project:

| entry | kind |
| --- | --- |
| `~/src/personal` | checkout root — every repo under it |
| `~/src/lelapa` | checkout root — every repo under it |

Anything narrower (a single repo that ships `.agents/skills`, say) is a *project*
entry: make it interactively under pi, or seed it by hand. It needs no mirroring
anywhere — every variant reads the same file.

**One store, one policy.** Upstream pi, pi-bolt, and PiG (under
`PIG_USE_PI_DIRS=1`) all read `~/.pi/agent/trust.json`, so a `pi-use` flip re-asks
nothing and there is a single trust boundary to audit. Seed it:

```sh
home=$(cd -P "$HOME" && pwd -P)   # a symlinked $HOME must not leak into the keys
s=$HOME/.pi/agent/trust.json
mkdir -p "${s%/*}"; [ -s "$s" ] || printf '{}\n' >"$s"
jq -S --arg home "$home" '. + {($home + "/src/personal"): true,
    ($home + "/src/lelapa"): true}' "$s" >"$s.tmp" && mv "$s.tmp" "$s"
```

Keys are canonical absolute paths, and matching is exact: the resolver walks up
from a canonicalised cwd comparing raw keys, so a non-canonical key trusts
nothing. `check.sh` asserts the set in the single store, so changing this table
means editing `_PI_TRUST_ENTRIES` in `check.sh` too. It is a security statement:
anything cloned under a trusted prefix can load that project's settings and
extensions, and under PiG in shared mode that grant is exactly the same one —
`PIG_USE_PI_DIRS=1` is a config switch, not a trust decision.

## Models

| Model | Role | Rationale |
|------|-------|-----------|
| `magpie/group/deepseek-v4.1-flash` | Daily driver / worker / pairing driver / web-search summaries (default) | Fast, economical Go-quota use and a strong fit for routine coding work; the only one of the two DeepSeek Flashes that takes images. Two members (Personal then Work) routed `rotate`: concurrent sessions alternate accounts for aggregate throughput, a session keeps the account that answered while its cache is warm (`stays=auto` default), and a 429/403 fails over to the other subscription. The default model, the worker/driver pins and web-search summaries all name it |
| `magpie/group/glm-5.3` | Oracle | GLM family is preferred for reasoning escalation; low-volume oracle use justifies the fuller model. Two GLM-5.3 members routed `rotate`: concurrent reasoning-class sessions alternate Personal/Work instead of queueing behind Personal |
| `magpie/group/glm-5.3-flash` | Pairing navigator / alternative worker | Scout-and-direction work is read-only probing plus one step of planning, so the navigator rides the cheaper GLM Flash. Two GLM-5.3-Flash members routed `rotate` |
| `magpie/group/hy4` | Second reasoning rung | Same escalation class as the oracle from the other vendor: cheaper per token than GLM-5.3 ($0.83/$2.50 vs $1.40/$4.40) on the same 983k window (the gateway's cap), but a 64k output cap and only `high` thinking. Use it as an independent second opinion, not as the oracle. Two Hy4 members routed `rotate` |
| `magpie/group/hy4-flash` | Reviewer / scout / summarizer | Review is a short read-only pass, so it rides the flash tier of the `hy4` second reasoning rung, inside the Go subscription. It replaced GLM Flash, which had replaced Haiku (30-day retention plus a >100k-token price tier made Haiku the wrong model for review). Deliberately not the `-free` sibling: that one trains on prompts and is barred from this config by check.sh. Two Hy4 flash members routed `rotate` |
| `claude-bridge/claude-sonnet-5-5` | Manual premium control — alternative/peer to the Oracle | Mature second opinion covered by the Claude Pro entitlement; the manual chat pick (Ctrl+P) |
| `claude-bridge/claude-opus-5-5` | Advisor subagent / exceptional manual escalation | Independent second opinion from a different model family — the cross-family peer of the oracle: the oracle escalates inside the stack, the advisor judges it from outside. Dispatched by `/second-opinion` when the ask is independence rather than depth. Also the highest-quality premium control; Ctrl+P only. The one agent pin outside the magpie rotate groups, covered by the Claude Pro entitlement |

Experimental `*-exp` models are excluded from the normal roster. Web
summaries, when requested, use the daily-driver model. The obsolete OpenRouter
provider registration is gone, and pi holds no direct OpenCode Go credential:
magpie (placeholder loopback key) is the only Go route, and a `claude-bridge/*`
pick is the manual alternative when the gateway is down.

`models.json` limits follow the official specs and the vendors' own agentic
benchmark harnesses: `deepseek-v4.1-flash` 1M context / 384k output (DeepSeek
API docs, DeepSeek Harness at 1M), `glm-5.3` 1M / 128k (the Terminal-Bench 3.0
and FrontierSWE runs both budget 128k output), `glm-5.3-flash` 1M / 128k (the
HF card), and the Hy4 pair at the gateway's served 983k / 64k. Costs and
reasoning levels mirror magpie's `/v1/models` catalog verbatim, so a price
change upstream is a `models.json` edit, not runtime discovery. `check.sh` pins
the numbers. Compaction `reserveTokens` per model equals that model's output
cap — the worst case where a full-length response must still fit before
compaction fires — which for the GLMs is exactly the 128k output budget their
official harnesses use. The `claude-bridge` pair carries Anthropic's own
Messages-API limits (1M context, 128K output) in the `model-list-trim`
snapshot, pinned by its test, with the same reserve rule.

## Claude Code bridge

Premium turns run through `npm:pi-claude-bridge`: it drives the installed
Claude Code over the Agent SDK and registers its models as `claude-bridge/*`,
so the subscription is consumed the way Claude Code consumes it. It needs an
authenticated `claude` binary (the Agent SDK ships its own copy of Claude Code;
`provider.pathToClaudeCodeExecutable` overrides it), not a pi credential.
Config: `agent/claude-bridge.json`
(stowed — see the write-back note below).

The `claude` binary on PATH is Claude Code's **native install**, not a mise copy:
`ensure_claude()` in bootstrap.sh runs Anthropic's installer (`~/.local/bin/claude`
→ `~/.local/share/claude/versions/<v>`) and keeps it on latest with `claude update`
— the app owns itself, for the same reasons pi does (AGENTS.md). Note what the
bridge actually executes: by default the Agent SDK's *bundled* Claude Code, with
`provider.pathToClaudeCodeExecutable` reserved for overriding it. The PATH binary
is the interactive CLI; what the bridge needs from it is the shared credential
store (`~/.claude` plus the macOS Keychain entry), which is why moving claude off
mise is transparent to the bridge.

- `provider.plan` — `"pro"` (default); `"max"` unlocks Opus 4.6's 1M window.
- `provider.strictMcpConfig: true` — blocks `~/.claude.json` / `.mcp.json` MCP
  servers inside bridge turns.
- `askClaude.enabled: false` — AskClaude is a separate, uninstalled package;
  `true` makes the bridge warn once per pi process. `allowFullMode: false` is the
  backstop if AskClaude is installed; `pi-check` hides the tool (it can be given
  `mode: "full"`).

Both `provider.plan` and `askClaude.enabled` stay declared as a legacy guard:
older bridge releases wrote a one-time `startupNoticeShown` flag through the
stowed symlink when either key was unset. `check.sh` still pins both keys;
installed 0.13.0 no longer has that write path.

Context windows follow what the bridge has *measured*, not what pi-ai declares:
Opus 5.5 and Sonnet 5.5 are served at 1M through the `[1m]` suffix, Haiku 5.5 at
200K. `provider.longContextExtraUsage` opts into the metered 1M paths (only
Opus 4.6 and Sonnet 4.6 are gated on this plan). Bridge
models are registered at `cost: 0`, so `/usage` counts their tokens but reports
no USD for them — read that quota from Claude Code instead.

Upstream notes an Anthropic Agent-SDK billing change that was announced and
then unannounced; a metered turn would show up as non-zero spend.

There is deliberately **no** direct Anthropic credential here. pi's native
`/login` → *Anthropic (Claude Pro/Max)* does mint a real subscription grant, but
a request carrying pi's harness system prompt is treated as a third-party app:
`400 … "Third-party apps now draw from your extra usage, not your plan limits"`.
Verified — a minimal `--system-prompt` succeeds where pi's normal prompt 400s.
pi-claude-auth concealed this by pinning Claude Code's version "for billing
header computation" (impersonation); the bridge is the supported route, because
it does not forward pi's system prompt verbatim — pi's structured parts are
re-projected into Claude Code's own preset. Everything Claude goes through
`claude-bridge/*`, and no `anthropic` entry is kept in `auth.json`, so nothing
can silently bill extra usage. Do not reintroduce `pi-claude-auth`
either: it copied Claude Code's Keychain credential into `auth.json` and
re-synced it every five minutes, so both sides rotated **one** refresh token.

## Escalation

Defined in `agent/APPEND_SYSTEM.md` (always in the system prompt — keep lean).
Principle-driven: escalate on **uncertainty**, not failure count. No rigid
file-count thresholds. Explicit skip-list for self-correctable errors (typos,
wrong paths, missing imports).

```
Worker (Pro)
  ├─ uncertain about root cause / surprised by result → oracle: diagnose
  ├─ need plan before multi-file work                 → oracle: plan → .pi/plans/<slug>.md
  ├─ oracle failed                                    → advisor: cross-family read (bridge to Opus)
  ├─ advisor also failed                              → ask user (Ctrl+P to Opus)
  └─ after non-trivial change                         → reviewer → fix → re-review once → oracle if stuck
```

Subagents run in isolated pi subprocesses (`agent/extensions/subagent/` loads the
example pi ships, from the active release — nothing to re-vendor on upgrade).

## Read-only posture

There is no modes extension. pi's own flags cover it:

| Intent | How |
|--------|-----|
| full execution (default) | run `pi` |
| read-only | `pi-check` = `pi -xt edit,write,AskClaude,subagent` (`base/fish/.config/fish/functions/pi-check.fish`) |
| conceptual / chat | Ctrl+P to `claude-bridge/claude-sonnet-5-5` |

`-xt` is a denylist over the inherited default set, so `read` and `bash` stay
active — which the `<skills>` section requires. `AskClaude` is listed because it
accepts `mode: "full"`.

What the extension had and the flags do not: the mode was session-persistent
(survived resume, cycled with Ctrl+Alt+M), it injected a per-turn `[CHECK MODE]`
reminder, and entering it force-locked every registered infra guard. `pi-check`
is per-invocation, injects nothing, and does not touch guard state — a guard
stays locked only while you leave it locked. The `/check` shell allowlist (a
213-line read-only command list) is gone too: `pi-check` removes the write tools
and leaves command classification to the safety layers. Neither the flag nor the
alias makes a shell command read-only, so treat `pi-check` as "no direct writes",
not as a sandbox.

### Infra mutation policy (L3)

There is no infra write gate in this repo any more. `aws`, `az`, `gcloud`, `kubectl`
and `terraform` are covered by cc-safety-net's rulebooks (four official, plus a local
kubectl book because the catalogue has none), which fire on
`hypa_shell` as well as `bash` — measured: `terraform destroy`, `aws s3 rm s3://…`
and `gcloud projects delete` block, `terraform plan` and `ls` pass, and a script
body is read (`sh /tmp/probeA.sh` blocks). A denial is final: approving an operation
means running it yourself in another terminal. `docs/AGENT-SAFETY.md` §2 L3 is the
contract and §4 prices the lost in-session confirm.

Known false positive: cc-safety-net is quote-unaware, so CLI names inside a
`git commit -m "…"` message parse as invocations and block — commit via
`git commit -F <file>` instead, and keep guarded-CLI name lists in a script file
rather than inline.

### Subagent safety (defense-in-depth)

Subagent processes spawned by pi (`oracle`, `reviewer`, etc.) load the same
extensions, so the secret-path guard and L3 apply there too. The guards hook
`hypa_shell` **and** `bash` (one shared list in `publish-guard.ts`), and pi-hypa's
replace filter drops a builtin only when its hypa twin is in the *same* active tool
list — so the hypa half holds only because `agents/*.md` request the hypa tools.
An agent that asked for `bash` would get native bash, which the secret-path guard
does not see (L3 does); `check.sh` asserts the agents never do.
General shell (test runners, builds) stays unguarded because oracle needs it for
diagnosis; the read-only constraint for non-infra commands relies on the agent
prompt, not a tool gate.

## Web search

**Brave Search, falling back to Exa**, via `pi-web-access` 0.48.0. Config at
`~/.pi/web-search.json` (`base/pi/.pi/web-search.json`): a `searchRouting` route
`brave → exa`, the `none` workflow (bounded raw results, no curator, no summary
model call), and `webSearch.allowedProviders: ["brave", "exa"]`. `summaryModel`
stays pinned by `check.sh` for curator summaries on demand. Keys resolve
per search through `~/bin/web-search-key`, which sources `secrets/env.fish` (git-crypt'd)
in a short-lived `fish` child and emits the value of exactly `BRAVE_SEARCH_API_KEY` or
`EXA_SEARCH_API_KEY` and nothing else, so the repo holds no credential and search works
without `creds` — Paseo agents included, measured (AGENT-SAFETY §5). The getter's own
stderr never
reaches the tool, so a failure shows only as `… credential resolution failed:
command-failed`: run `~/bin/web-search-key BRAVE_SEARCH_API_KEY` by hand to see why
(git-crypt locked, fish missing, empty value).

The Firecrawl/Eyes fetch path was removed 2026-11-21: measured on pi-web-access 0.48.0,
its SSRF guard rejects a LAN `firecrawlBaseUrl` without `ssrf.allowRanges`, so this config
could reach no host. Re-entry needs a host-level override for `web-search.json` (it is one
stowed symlink — GOTCHAS) plus `ssrf.allowRanges`, not a base edit.

**Fetch runs through curl-impersonate.** `fetchContent.curl: "curl_chrome146"` makes
pi-web-access' direct HTTP page fetch (the `fetch_content`, `web_search includeContent` and
`source_check` paths) spawn the upstream wrapper instead of Node's fetch, so the request
carries a browser TLS fingerprint and User-Agent. Measured on a 10-URL bot-protected corpus
2026-12-16: Node fetch read 2/10 (its default User-Agent is `OpenAI File Downloader,
XaiImageApiFetch/1.0`), curl_chrome146 read 3/10 (added Zillow). The tool is mise-owned
(`github:lexiforest/curl-impersonate`, pinned 2.4.2 in `base/mise`), so its shims sit on
PATH wherever mise's node does — the assumption pi already makes. A missing shim is a hard
failure, not a fallback: every direct fetch returns `fetchContent.curl command not found`, so
run `mise install` on a host after the pull and before a session needs a direct fetch
(or `mise install github:lexiforest/curl-impersonate@2.4.2` beforehand). The wrapper name embeds the browser
version, so the mise pin and this JSON string move together in one commit. The search APIs
(Brave, Exa) and `auth`-profile fetches keep Node's fetch. wigolo was trialled as an MCP
fetch fallback the same day (3/10 real plus 2 hollow challenge successes, ~1.4 GB of install
and caches) and rejected.

The search route's fallback covers named failure kinds only — `quota | transient | network |
invalid-response | empty` (the last is a successful search with no results). A
Brave `auth`, `credential`, `invalid-request`, `config` or `aborted` failure
stops the route; `fallbackOn` does not accept those kinds, and an unresolvable
key should be fixed, not routed around. `source_check` rides the same route, and
config is read per process, so a running session keeps the old route until it
restarts. Per the package's own config reference (README §Configuration): a
scalar `provider` takes precedence over `searchRouting`, the allowlist refuses
other providers even when named per call, and `provider: "all"` aggregates only
the listed ones.

Hence **no scalar `provider` key** — one would silently disable the route — and
`check.sh` asserts its absence, because the curator's provider picker writes
that scalar back through the stowed symlink into this tracked file. An explicit
`provider: "exa"` on a call is honoured (Exa's `category` filter is the per-call
reason); other names are refused before any request.

Brave stays primary for its SOC 2 Type II Zero Data Retention. **Exa has no ZDR on
this plan**: Exa's ZDR is an Enterprise feature enabled per team ($12k/yr, 25
QPS), and its privacy policy says query data is used to train and fine-tune its
models — Exa acts as a processor under a DPA for API customers, but that
document's substance could not be verified (the public page renders no body).
So Exa is a fallback on Brave's failures, never a peer, and the query-hygiene
rule in `agent/AGENTS.md` applies to it exactly as to any other engine.

## ZDR posture

| Provider | Model(s) | Training? | Retention |
|---|---|---|---|
| Brave Search API | — | No | Zero (SOC 2 Type II) |
| Exa (keyed API) | — | Per privacy policy: queries train models | No ZDR here — Enterprise-only, enabled per team |
| OpenCode Go (Zen) | `deepseek-v4.1-flash` (daily driver, worker and pairing-driver subagents, on-demand web-search summaries), `glm-5.3` (oracle), `glm-5.3-flash` (pairing navigator), `hy4-flash` (reviewer), `hy4` (second reasoning rung) | No | Zero (paid tier) |
| Anthropic (Claude Pro/Max) | `claude-sonnet-5-5`, `claude-opus-5-5` — all via the Claude Code bridge; no direct API route | No | Zero (subscription terms) |

**Caveat:** OpenCode Go's **free** tier models (suffixed `-free`) explicitly
permit training. None are in the catalog today, and `check.sh` enforces that
`summaryModel` and all model entries in the `settings.desired.json` template are
free of `-free`
variants. The summary model here is the paid `deepseek-v4.1-flash` (no suffix)
— safe.

## Observability

**pi:** `@tmustier/pi-usage-extension` (installed via the template's `packages`
list)
provides a `/usage` command with a full TUI dashboard: braille line-chart
explorer (cost/tokens/messages over time, per-provider/per-model), sortable
table with export to CSV, and automated insights (cache-miss alarms, project
mix, burn trend, upfront tax warnings). Uses **real USD cost** from API
responses — when you're on subscriptions the marginal cost is £0; the dashboard
quantifies your subscription value and flags when metered fallback spend is
non-zero. Entirely local (reads `~/.pi/agent/sessions/` JSONL), no external
service, no ZDR compromise. Exception: `claude-bridge/*` turns are registered
at `cost: 0`, so they appear with tokens and no USD — read their quota from
Claude Code, not this dashboard.

**Jan:** Native per-conversation usage display. A unified cross-tool tracker
is deferred, and no item tracks it — revisit if the per-tool dashboards stop being
the answer.

## Hypa integration

This config uses `@hypabolic/pi-hypa` in **additive mode** (`~/.hypa-pi/config.json`:
`{"mode": "additive"}`) plus `extensions/loadout-guard.ts`, which hides the
declarations of Pi's `read`, `bash`, `grep`, `find` and `ls`. The model sees
the Hypa equivalents only (`hypa_shell`, `hypa_read`, `hypa_grep`, `hypa_find`,
`hypa_ls`) — the same loadout replace mode produced.

Why not replace mode: PiG and pi render the `<skills>` system-prompt section
only while a builtin `read` or `bash` is ACTIVE, and pi-hypa's replace filter
removes both through `setActiveTools()`. Every skill then leaves the prompt
silently while `/skill:<name>` keeps working (lean-ctx issue #2260 is the same
bug in another tool). `prepareLoadout`'s `hiddenDeclarations` keeps them active
and merely undeclared, which satisfies the gate at no token cost.

Because commands arrive through `hypa_shell` rather than the native `bash` tool,
L3 (cc-safety-net) is what classifies the command, on whichever of the two names
arrives. `check.sh` pins the mode, the guard files, and a zero-token probe of the
live system prompt (skills listed, read/bash hidden but still active). In the
subagent processes nothing changed: their `tools:` lists name the hypa tools, so
requesting `bash` there would restore a natively-named shell — harmless for L3,
which sees both names. `lib/secret-paths.test.ts` is exercised by `check.sh` to
prevent regressions.

## File map

```
.pi/
├── web-search.json              → ~/.pi/web-search.json (pi-web-access config)
└── agent/                       → ~/.pi/agent/
    ├── settings.desired.json    tracked INTENT: provider, default model, cycle set
    │                           (pi never reads this file; the live one is
    │                            ~/.pi/agent/settings.json, host-local/untracked)
    ├── models.json              the five magpie groups with their curves and clamps
    ├── claude-bridge.json       Claude Code bridge provider + AskClaude config
    ├── AGENTS.md                global rules (web search hygiene)
    ├── APPEND_SYSTEM.md         escalation ladder (always-on; keep lean)
    ├── agents/                  oracle, advisor, worker, worker-alt, reviewer, navigator, driver
    ├── prompts/                 /second-opinion, /status, /wrap-up (user-typed only;
    │                            status renders wrap-up's six stopping criteria)
    └── extensions/
        ├── subagent/            delegation tool (loads pi's shipped example)
        ├── optional/            NOT auto-loaded; enabled by the settings template,
        │   └── secret-path-guard.ts  denies FILE-tool paths under secrets/
        │                        (the appliance strips this whole directory)
        ├── loadout-guard.ts     hides builtin tool declarations the hypa twins own
        ├── publish-guard.ts      L4: scans a publish payload before it leaves
        ├── settle-notify.ts      tmux ! flag on a settled or blocked agent
        ├── table-repair.ts       inserts missing GFM table separators, escapes | in code spans
        └── lib/
            ├── secret-paths.*    the secrets/ predicate behind L2 (+ node --test)
            └── table-repair.*    GFM table scan/repair behind table-repair.ts (+ node --test)
```

## Shared core vs. profile

Everything under `agent/` except `settings.desired.json` is the **shared
core**: generic, host-agnostic, and free of deployment-specific defaults. The
laptop profile is the `settings.desired.json` template in this repo — intent
only, and never written by pi. The file pi actually reads and rewrites is
`~/.pi/agent/settings.json`: host-local, not stowed, not tracked, refreshed from
the template by `pi-settings-apply`. Other deployments own their own template
and any host-specific overlay extensions in their deployment repositories — they
are NOT tracked here, and the shared core must stay free of references to them.
The one exception, and the shape any future one must take: `publish-guard.ts`
defaults its secret store to this deployment's `~/dotfiles/secrets/env.fish` and
reads `PI_SECRETS_FILE` first, so a copy elsewhere needs no edit. `check.sh`
allows that literal in that file and no other.
`check.sh` enforces this.

## settle-notify

`agent/extensions/settle-notify.ts` — raises `@pi_waiting` on the pane's tmux window when
the agent wants a human: `agent_settled` (skipped when the run was aborted) or a blocking
prompt (`ui_prompt_start`). `agent_start` and the tmux config's own focus hooks clear it,
so the window list reads as an inbox rather than a log. `tmux.conf` renders it as `!`.
Outside tmux there is no window to mark and the handler does nothing.

The desktop push it used to carry (macOS `osascript`, a zero-dep WinRT toast on WSL,
`notify-send` otherwise) was retired in 2026-12: worktrunk's `🤖`/`💬` marker in `wt list`
covers the cross-repo view, and a second mechanism for the same fact was not worth a
transport, a mute switch and a base64 seam to keep correct.

## Model selection

Model selection is pi's. The picker offers `enabledModels` (pi-native —
`settings.md`), and the curated set is the five magpie groups, one per model,
each routing `rotate` across Personal and Work. `check.sh` asserts that:
the group policy lives in `base/magpie/desired.json`, so both Go subscriptions
are used (each group alternates sessions across Personal and Work and fails over
to the other subscription on a 429/403) without converting Go usage into
metered pay-as-you-go spend or changing the requested model id.

Paseo reads pi's catalogue over RPC (`get_available_models`), which ignores
`enabledModels` — it returns every model of every registered provider. The
`extensions/model-list-trim.ts` extension trims that catalogue to the roster's
intentional rows: the 5 magpie groups (as `models.json` already declares them)
and `claude-bridge` to the two documented manual picks — 7 rows instead of 55.
pi holds no direct `opencode-go` credential, so that provider registers nothing.
The trim replaces a provider's list wholesale. `pi --list-models` outside a session
still shows the untrimmed claude-bridge rows because the bridge loads after
extensions and the trim of it runs on `session_start`.

A custom `model-switch` extension used to provide `/use`, `/cycle`, `/models` and
two automatic fallback paths (status-driven and text-driven). It was deleted in
2026-12 in favour of pi's own selection. What that costs, recorded so it is not
rediscovered as a bug:

- A lapsed OpenCode Go subscription no longer hops to the `opencode` twin;
  magpie's routing groups now handle it (every group rotates across Personal and
  Work and fails over to the other subscription) before a 429/403 reaches pi. If
  both subscriptions are out, every request fails until a human acts.
- Nothing re-probes the primary on `session_start`, so nothing undoes a model a
  session pinned. The chat model is a manual pick (Ctrl+P), not a mode that
  re-pins itself on resume.
- A model outside `enabledModels` is no longer offered by the picker. Adding one
  there is the lever, and `check.sh` will object until its curation assertion
  says otherwise.

The measured harness facts those fallback paths were built on are still true and
still worth knowing — see `docs/GOTCHAS.md`, "`after_provider_response` never
fires for a pre-stream HTTP error".

## Tests

```bash
cd base/pi/.pi/agent/extensions
node --experimental-strip-types --test lib/secret-paths.test.ts
node --experimental-strip-types --test lib/publish-scan.test.ts
pi -p --no-session "Reply OK"   # smoke: extensions parse and load
```

Prompt text (`APPEND_SYSTEM.md`, the global `AGENTS.md`, the subagent contracts)
has no unit test. `pi-smoke.sh` runs three behavioural scenarios and counts tool
calls; `docs/PROMPT-EVAL.md` holds the pass signatures, the measured baseline, the
method caveats, and the 340-word budget `check.sh` enforces on
`APPEND_SYSTEM.md`. Run it on both sides of a prompt change — it costs
`runs x 3` real model turns per side.
