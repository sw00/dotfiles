# magpie gateway config

Tracked intent for the magpie gateway: which providers exist, which models they
expose, their route groups (one `group/<model>` per model, rotating across the two
OpenCode subscriptions), the
settings that govern updates and redaction, the two governance switches
(accounts discovery, sessions read), and the `magpie-artifacts` MCP entries in pi
and Claude Code. `magpie-apply` (in `base/fish`) reads `desired.json` and drives
the magpie CLI to match it; `magpie-apply --promote` writes live UI edits back
into the template.

A host may also carry a bare overlay file `hosts/<host>/magpie.desired.json`
(host = `hostname -s` lowercased; never a stow package). The overlay replaces
WHOLE top-level keys of the base template for the five template keys (`providers`,
`groups`, `settings`, `governance`, `mcp`): an overlay key replaces the base key
entirely, omitted keys inherit `base/magpie/desired.json`, and any other top-level
key is rejected. `magpie-apply` and `-n` compare the merged view. `hosts/x13yg2` and
`hosts/x1eg2` are Personal-only: their overlays keep only `opencode-go-personal`
and reduce the five route groups to one Personal member each, so OpenCode Go Work
and team LLMs are not declared on those hosts.

Not a stow package. `~/.config/magpie` is magpie-written state full of live keys
and runtime files (`logins.json`, `usage.jsonl`, `routing/`, quotas), and stowing it
would put symlinks under a directory the app rewrites. `secrets/` sets the precedent
for a tracked, non-stowed repo directory. `providers.json` and its `.bak` sibling are
credentials: the pi file tools deny both, and cc-safety-net's `secret_protection.deny_paths`
denies shell reads; use `magpie providers` for the masked view.

## Ownership map (one writer per file)

| owner | files |
|---|---|
| this template | providers, exposed models, fallbacks, routing groups; settings (update posture, redaction) and governance keys (accounts discovery, sessions read); the `mcp` block (which agents get the magpie stdio servers) |
| magpie-apply (this template, via its CLI) | the `magpie-artifacts` and `magpie-browser` entries in `~/.pi/agent/mcp.json` and `~/.claude.json` (host-local, never stowed) |
| magpie | `~/.config/magpie/*` (its own data dir: providers, keys, live settings, accounts, catalog, usage, profiles), the library, library instructions blocks, skill folders |
| bootstrap (via magpie's own command) | autostart (the app's plist on macOS, the systemd --user daemon on Linux/WSL) |
| nothing tracks these | skills, accounts and logins, quotas, usage, profiles, window, tray |

magpie is an endpoint, never an owner of pi, Paseo or Claude config: nothing here is
stowed from its files, and the intent stays in this repo. It does write some of them, and
this table is what catches each write:

| path | written when | caught by |
| `~/.config/magpie/*` | always (its own data dir) | nothing, by design |
| `base/pi/.pi/agent/models.json` (through the stow symlink) | a live provider or group change | `check.sh`'s clamp pins |
| `~/.pi/agent/settings.json` `model` | the Agents page, `magpie pi <model>`, `magpie use`, `magpie <agent> disconnect` | `pi-settings-apply`, which reverts it |
| `~/.claude/settings.json` (through the stow symlink) | a library sync carrying a tool rule (seen 2026-12-17) | `check.sh`'s Artifact pin |
| `~/.pi/agent/mcp.json`, `~/.claude.json` | `magpie-apply` (owner), and the library when its record ticks that agent | `magpie-apply -n`; the library-tick check in `check.sh` |

Never drive pi from magpie: `magpie pi <model>`, `magpie use`, `magpie <agent>
disconnect` and `magpie uninstall` rewrite pi's settings from magpie's own snapshot — the
template is the writer.

The one deliberate exception is MCP client entries: `magpie-apply` owns the
`magpie-artifacts` and `magpie-browser` entries (the magpie app's own `magpie mcp artifacts`
and `magpie mcp browser` stdio servers) in pi's and Claude Code's host-local MCP files,
while its instruction and skill libraries stay off and `~/.agents/skills` keeps owning
skills. The library serves only clients dotfiles does not manage (Claude Desktop,
Claude-3p, the Cline CLI, the Copilot CLI); its records tick no agent dotfiles owns. The
library router, which would add one `magpie` endpoint per agent, stays off by decision:
its costs and the revisit trigger are in `docs/STACK.md` §MCP rule.

## Template schema

A top-level object with a `providers` array (required; it may be empty when only
`groups`, `settings`, `governance` and `mcp` are declared), plus the optional
`groups`, `settings`, `governance` and `mcp` objects. In a provider entry `id`
and `preset` are required; the rest are optional, enforced only when declared.

| field | meaning |
|---|---|
| `id` | magpie's provider id |
| `preset` | a `magpie presets` id |
| `keyEnv` | name of a var in `secrets/env.fish`, used only when creating the provider |
| `name` | display name |
| `models` | exposed model list (non-empty list of strings), compared as a set |
| `fallback` | non-empty list of `provider/model` or `group/<id>` refs |

A group entry declares one routing group in magpie's top-level `groups` list.
All four fields are required:

| field | meaning |
| `id` | the group id; magpie stores it and the gateway exposes the model as `group/<id>` |
| `name` | display name; `magpie group add` derives the id from this name, so the slug must equal `id` |
| `models` | non-empty ordered list of provider/model (or `group/<id>`) member refs; order is the routing priority for `routing=order` |
| `routing` | magpie routing mode (`order` = first member until it cannot answer, then the next; `rotate` = each message to the next member's account, its tool calls with it) |

The five route groups are named for the model (`group/<model>`, e.g.
`group/deepseek-v4.1-flash`) and each lists the same model on both OpenCode
subscriptions — `opencode-go-personal/...` (Personal) before
`opencode-go-work/...` (Work) — with `routing: rotate`: concurrent sessions take
turns on Personal and Work for aggregate throughput, a session keeps the account
that answered while its cache is warm, and a 429/403 fails over to the other
subscription. They are pi's defaults (and Paseo's, since its profiles carry no
model): the default chat model, worker/driver, oracle, navigator, reviewer and
web-search summaries each pin the semantic id for their model. A one-member group
is valid too: magpie accepts a one-member rotate group, and the Personal-only
`hosts/x13yg2` and `hosts/x1eg2` overlays use one Personal member per group.

`settings` is an object of `magpie settings` keys, each with its declared JSON
type; the only keys `magpie-apply` tracks are the ones in its type table.

| setting | type | meaning |
| `noAutoUpdate` | switch (bool) | true keeps magpie from updating itself on its own |
| `updateChannel` | string | `stable` or `daily` |
| `redact`, `redactPersonal`, `redactWordsAnyCase`, `redactWordsWhole`, `redactShape` | switch (bool) | request-text redaction; all off, and the stack claims no redaction |
| `redactKinds` | object | redaction kinds map, `{}` = none |
| `redactWords` | list | redaction word list, `[]` = none |

`governance` is an object of two on/off strings.

| key | meaning |
| `accountsDiscovery` | whether magpie reads agents' sign-ins and serves them as subscriptions |
| `sessionsRead` | whether magpie may read any agent's session history (`off` = none) |

`mcp` declares the MCP client entries `magpie-apply` writes. `clients` is a
non-empty list of `pi` and `claude`; `servers` maps a server name (`[a-z][a-z0-9-]*`)
to its `args` (non-empty list of strings) and optional `toolExposure` (pi only;
each value one of `codemode`, `deferred`, `direct`, `hidden`). The template never
names `command` or `env`: apply resolves the command from the magpie binary on
PATH (`realpath`, so `~/.local/bin/magpie` becomes the app bundle) and nothing
needs env.

| client | file | entry shape |
| `pi` | `~/.pi/agent/mcp.json` | `{"command", "args", "toolExposure"}` under `mcpServers.<name>` |
| `claude` | `~/.claude.json` | `{"type": "stdio", "command", "args", "env": {}}` under `mcpServers.<name>` |

The template names env vars, never keys. Rotation is `magpie provider set <id> key=…`.

## Apply rules

- Host overlay: apply and `-n` operate on the merged view (overlay keys replace
  base keys whole). An overlay that shrinks `providers` must therefore also
  declare `groups` whose members only reference the remaining providers.
- Partitive: touch only what the template declares, never remove anything. No
  `provider rm`, no fallback clear, no `group rm`; an explicit shorter `models`
  list DOES replace (shrink) the exposed list, because `provider set <id> models=a,b`
  replaces the whole list. A declared `models` or `fallback` must be a non-empty
  list: `{"fallback": []}` can only mean "clear", and `models=` is not a clear —
  magpie removes the field and resets the exposed list to the preset default
  (measured: opencode-zen went 2 → 24 models). Either empty list is rejected
  before any magpie call; omit the field to leave that live field alone.
- Groups are compared as ordered records: `models` order matters for `order`, so a
  reorder is drift even though the provider `models` set compare ignores order.
  An absent group is added with `magpie group add <name> models=… routing=…`.
  Because a name in use replaces that group, apply preflights that the declared
  `id` equals the slug of `name` and that no live-only group already uses the
  name before any mutating call; after the add it also verifies the declared id
  landed. Drift goes through one `magpie group set <id>` carrying only the
  changed fields. Live-only groups stay untouched.
- Settings and governance are partitive the same way: only the keys the template
  declares are read and set, so a provider-only template makes no settings call.
  Settings go through `magpie settings set <key> <value>` — `on`/`off` for a
  switch, bare text, JSON for an object or list — and are read back with the
  read-only `magpie settings get <key> --json`. Governance goes through
  `magpie accounts discovery <on|off>` and `magpie sessions read <on|off>`, read
  back by the same command with no argument. No key reconciliation: apply never
  compares or rotates live provider keys.
- Every declared key and value type is validated before any magpie call: an
  unknown setting name or governance key, or a value of the wrong type, exits 1
  naming the key and never reaches the CLI.
- MCP entries are partitive like everything else: only the servers the template
  declares are written, and every other key in the client file (Claude Code's own
  state, other MCP servers) is preserved. The files are host-local, so apply
  refuses to write through a symlink and refuses to rebuild an unparsable
  `~/.claude.json`. A server dropped from the template is never removed.
- `magpie-apply -n` prints what would change and makes no mutating magpie call
  (one read-only `magpie data` query, plus one read-only query per declared
  setting and governance key). Exit 1 on drift, 0 when converged.
- Exit codes: 0 converged, 1 drift or error, 2 bad argument.
- Keys are never printed. `keyEnv` resolves from the environment, else from
  `secrets/env.fish`; a locked file exits 1 naming var and file.
- Caveat: `magpie provider add <preset> <key> id=<id>` passes the key in argv, so
  it shows in `ps` for the life of the call.

## Promote (live → template)

`magpie-apply --promote` is the other direction: after tweaking magpie in its UI,
it reads the live state and rewrites `desired.json` for every key the template
tracks. Manual only — bootstrap calls `magpie-apply` with no flag, and `check.sh`
tombstones `--promote` in `bootstrap.sh`. `-n --promote` prints the change list and
writes nothing (exit 1 on a would-change, 0 when converged).

With a host overlay, promote writes each top-level key back to the file it was
sourced from: overlay-declared keys go to the overlay file, inherited keys to
`base/magpie/desired.json`. `mcp` stays in the file that declares it.

- Promoted: declared providers (`name`, `preset`, `models` in live order, `fallback`;
  `keyEnv` carried over from the template entry of the same id), every live group
  except `auto/*` (as `id`, `name`, `models: members`, `routing`), the declared
  settings keys, and the declared governance keys. `mcp` is copied through as is —
  it is repo intent, not live state.
- Not promoted: provider keys (never read for promote, never printed), live-only
  providers (reported; declare one by hand with its `keyEnv`), settings keys outside
  the type table, and display-only UI prefs (theme, tray, currency) that no CLI
  reads. A declared provider absent from live is dropped and reported.
- Promote → apply is a round trip: `magpie-apply --promote` then `magpie-apply -n`
  exits 0. Review the template diff with `git diff` and commit it.

## Updates

Auto-update is off in the template (`noAutoUpdate true`, `updateChannel stable`),
so magpie updates itself only when a human asks. `agents-update` carries a
`── magpie` section: it runs `magpie update` deliberately, prints the version
before and after, and fails soft with a message when the update cannot run
(offline). A magpie version move joins the `moved` list, so the same `pi-smoke.sh`
and PROMPT-EVAL pass that pi owes fires for it too — the binary serves every
request, so a moved binary is a new serving path. Bootstrap never forces
`magpie update` (check.sh tombstones it).

## Measured CLI facts (do not rediscover)

- magpie 0.1.6157 (updated 2026-12-17 from 0.1.4942) lists 43 Work / 40 Personal
  OpenCode models; the paid `hy4-flash` appears after the update and is exposed on
  both providers (`magpie provider models <id> +hy4-flash`). The retired
  `hy4-flash-free` is no longer in the template.
- `magpie group add <name> models=a,b routing=order` stores
  `{"id": <slug(name)>, "name": …, "members": ["a","b"], "routing": "order"}` in
  the top-level `groups` array of `providers.json`; the gateway lists it as
  `group/<id>` in `/v1/models`. Found `auto/<model>` groups are never stored.
- `magpie group set <id> name=… models=a,b routing=…` changes only the named
  fields; `models=` replaces the whole member list in order.
- `command -v magpie` on mbpm3 is `~/.local/bin/magpie` → the app bundle
  `/Applications/magpie.app/Contents/MacOS/magpie`; `magpie-apply` registers that
  realpath in the MCP entries. The live `~/.claude.json` stdio shape was measured
  2026-12-17 as `{"type":"stdio","command","args","env":{}}`.
- `magpie settings list [--json]` prints every setting with its current value,
  default, type and closed set of choices. `magpie settings get <key> --json` is
  typed (true/false, numbers, strings) and renders an empty object or list as
  `null`; without `--json` a switch prints `on`/`off` and text arrives quoted.
- `magpie settings set <key> <value>` takes `on`/`off` for a switch, a number,
  text, a list as `a,b,c` or a JSON array, and JSON for an object; it checks the
  value and saves it as the window does.
- `magpie accounts discovery` with no argument prints one prose line ("account
  discovery is on: …"); `magpie accounts discovery on|off` sets it.
- `magpie sessions read` with no argument prints a header and one `on|off <agent>`
  line per agent, `Not asked yet: no agent's sessions are read.` when none;
  `magpie sessions read on|off [all|<agent>…]` sets it.
- Measured governance state before apply (2026-12-16): `noAutoUpdate off`, `updateChannel ""`,
  `updateEvery 360` (a check every 6h), accounts discovery on, no agent's sessions
  read, every `redact*` setting off, `magpie gateway-key list` empty and
  `~/.config/magpie/library` absent.
- `magpie provider set <id> models=a,b` parses the comma list.
- `magpie provider models <id> a,b` takes the comma string as ONE model id.
- `magpie provider add <preset> <key> id=<declared id>` honors `id=` on 0.1.6814
  (measured in a throwaway data dir, both keyless and keyed). `magpie-apply` passes
  the declared id and still re-reads live state, stopping with exit 1 if the id is
  absent (a CLI that ignores `id=` picks its own or merges a repeat preset).
- `magpie provider add <id> preset=…` is rejected: `unknown field "preset"`.

## Free-tier note

The template no longer exposes `hy4-flash-free` (the 0.1.6157 refresh retired it
from the live provider list; `hy4-flash` is the paid model both subscriptions
serve). `check.sh`'s `-free` guard continues to cover pi's shared-core config.

## Extension point and autostart

To move a new responsibility into magpie later, add its block to `desired.json` and
teach `magpie-apply` that block — a new setting key also needs its type added to
`magpie-apply`'s table before the template may declare it. Never stow magpie's own
files.

Bootstrap enforces autostart through magpie's own command, per platform: macOS
runs `magpie autostart on` (the menu-bar app opens at login); Linux/WSL runs
`magpie daemon install` (the headless systemd --user service). The two both
serve port 3425, so they are never installed on the same host. The app owns its
plist — bootstrap never stows one (`load_macos_launch_agents` deliberately skips
plists outside `$DOTFILES`).
