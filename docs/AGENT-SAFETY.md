# Agent safety — the spec

Safety here means layers between an agent and the outcomes that cannot be undone:
a credential leaving the machine inside a published artifact, and an irreversible
act on live infrastructure. The intent is durable and the harness is replaceable —
each layer names the file that implements it, so the implementation can be swapped
without re-deciding the policy.

Every dated claim was measured on that date. Session-scoped working notes are
host-local scratch and never outrank this file — it is the contract. Each row
below names the file that must exist for the layer to be real, and `check.sh`
asserts that path — a layer whose file never landed is red, not believed. A
*capability* that is designed but deliberately unbuilt is recorded under §2.1 and in
§4 as a residual, never in a layer's row: a spec that describes intent as fact is how
the next session inherits a hole it thinks is covered.

## 1. Risk classes → layers

Ranked by what cannot be recovered. The letter is the owner's ranking; the table
is the mapping it implies.

| Rank | Class | Primary | Secondary | Residual (accepted) |
|---|---|---|---|---|
| b | secret exfiltration | L0 env hygiene; L3 secret-file rules + `secret_protection.deny_paths`; L2 secret-path gate on the file tools (`lib/secret-paths.ts`) | L4 scans outbound web-tool inputs; L3's secret-file rules on `hypa_read`/`hypa_grep` | non-shell interpreters; an executed file with no shell shebang and no `.sh` suffix (§2.1b); a symlink that points into `secrets/` or at magpie's store (the gates resolve lexically, §2.1a); a path-less search over *another* checkout that has a `secrets/` dir (closed for this repo by `.ignore`, which ripgrep honours — verified by `rg --files` listing no `secrets/` entry; `fd` honours it by design but was not installed on the host it was checked on — and a pi-hypa replacement tool that ignored it would reopen it, §2.1a); **harnesses other than pi carry only their own native guards**: Claude Code is configured in `base/claude` with an L2-equivalent `permissions.deny` for `secrets/` reads and an L3 cc-safety-net `PreToolUse` hook (settings shipped 2026-12; hook wrapper fixture-tested; the deny glob is not yet exercised in a live session; L4 stays pi-only; its Artifact tool and artifact MCP server are off via `enableArtifact: false`, probe I), while other non-pi harnesses still carry none of L2–L4 (Claude Code under Paseo, measured 2026-11-21) |
| c | credential in a published artifact | L4 publish guard | L1 pre-commit (this repo, staged files); Claude Code artifacts off (`base/claude` `enableArtifact: false`) | channels other than gh/glab/web tools |
| e | irreversible remote ops | L3 rulebooks (deny) | — | ops no rulebook names |
| a | infra mutation | L3 rulebooks (deny): the four official ones plus a LOCAL kubectl book, because the catalogue has none | — | argument-position false positives (§4); kubectl coverage is a hand-written destructive subset, not upstream's |
| f | silent wrongness | L5 feedback (`check.sh`, `pi-smoke.sh`, `PROMPT-EVAL`) | — | not a hook's job |

**Admitted 2026-11-21 — nono 0.82.0, declared, not attached, conditionally.** The
§8 six-point admission test passed with one condition: nono is *not* telemetry-free
out of the box. `update_check.rs` starts a background request on every command
except `run`/`shell`/`wrap`, writes an installation UUID to
`~/.local/state/nono/update-check.json`, and sends `X-Nono-UUID` on registry
requests; `pack_update_hint.rs` hits the pack registry. Both are gated by ONE
predicate: `update_check_opted_out()`, which `[updates] check = false` in the
stowed `base/nono/.config/nono/config.toml` makes true. Audit delivery and the
`profile_ref` product-analytics label need an explicit `nono platform login`,
which this setup never runs. `NONO_NO_*` env vars are optional defence in depth,
not declared here. `check.sh` pins the opt-out and tombstones the deprecated
`ubi:` backend. **This is a declaration, not a layer:** the boundary is attached to
no launch path yet (steps 5–8 are in `TODO.md`), so no session is sandboxed and
class (b)'s shell-read surface is unchanged. Measured control: §3 probe H.

## 2. Layers

| L | What | Attachment | Failure mode → detection |
|---|---|---|---|
| L0 | No credential is exported at shell startup. `creds <cmd>` loads them for one command, in that command's own process tree, and nothing else forwards them. | `base/fish/.config/fish/config.fish:4-26` (`creds`) | If `source secrets/env.fish` comes back → `check.sh` fails: a static pin on startup files (`check.sh:3170`) plus a behavioural login-shell probe printing names only, just below it |
| L1 | git-crypt at rest; `.githooks/pre-commit` names the offending path, never the matched text | `git` (`core.hooksPath`), `.githooks/pre-commit:74-77` | Bypassed with `--no-verify` → the L3 project rulebook blocks that invocation (`check.sh:3090` requires a blocked fixture per rule) |
| L2 | **Secret-path gate only** (since 2026-12; the infra write gate was deleted — §2.1 says why and what replaced it). `extensions/optional/secret-path-guard.ts` + `lib/secret-paths.ts` | One `tool_call` handler gates the FILE tools by path (`FILE_PATH_TOOLS` = read/grep/find/edit/write + the `hypa_*` mirrors): a path resolving under a directory named `secrets`, or to magpie's `~/.config/magpie/providers.json` or its `.bak` sibling, is denied outright — no mode, no confirm. It sits under `optional/`, so it loads only where the settings template lists it (the appliance strips the whole directory). Shell commands are NOT this gate's business: they are L3's | A hook that loads but is inert is UNVERIFIED — no check probes a live session. The decision is driven at the boundary (`check.sh`'s `safety: L2 denies hypa_read of secrets/env.fish, allows secrets/leak-patterns` calls the same `secretPathBlock` the hook returns), which is as far as a check can go without a live session; the magpie-store case is covered by the pinned suite and the same predicate |
| L3 | cc-safety-net: exact npm package declared in settings `packages` (`npm:cc-safety-net@2.8.1`). User config written as REAL files from `base/cc-safety-net` by `bootstrap.sh` (`_ensure_ccsn_config`) — **not stowed**, see §4; the four official rulebooks plus a local kubectl book are vendored there too; project rulebook in `.cc-safety-net/`; every *remote* rulebook ref pinned to a 40-hex commit (a bare name is a local source and needs no pin). Its tracked `policy.json` sets `secret_protection.deny_paths` for magpie's `~/.config/magpie/providers.json` and `.bak` sibling; both policy files are protected, so the user applies that proposal in a terminal (`cc-safety-net policy apply … --global`). | Its own pi extension `tool_call` hook. **Measured 2026-12: a command rule fires on `hypa_shell` as well as `bash`.** The user rule config declares `command_tools: ["hypa_shell"]`; the adapter routes an unknown tool name down the `unknown` path, where the core promotes it to a command invocation. `terraform destroy`, `aws s3 rm s3://…` and `gcloud projects delete` all block through the real adapter on `hypa_shell`, while `terraform plan` and `ls` pass. Script bodies are read: `sh /tmp/probeA.sh` blocks, and an unverifiable pipe (`cat x | sh`) is refused. 57 effective rules (54 user + 3 project). | (1) **Fixed 2026-12.** The user scope was inert — `User: Invalid (Unable to access user policy filesystem safely)`, `Effective rules: (none)` — because cc-safety-net opens the policy with `O_NOFOLLOW` and both files were stow symlinks. Isolated with a controlled pair (identical bytes: real file → Configured, symlink → Invalid). `bootstrap.sh` now writes real copies; `check.sh` asserts the live tree is a real, byte-identical copy with no symlink anywhere under it. (2) An adapter that routes an unlisted tool somewhere other than `unknown` would leave `hypa_shell` ungated, which is why the declaration stays pinned and asserted. The promotion itself is the *core's* (`policy.commandTools`), not the adapter's. A package that is present but half-configured still looks like a working layer: `doctor` is the only probe, and no check can drive a live hook. (3) The magpie-store paths are asserted statically and driven through the installed library with a throwaway `CC_SAFETY_NET_HOME`; live policy activation remains a user-terminal step by design |
| L4 | Publish guard: `extensions/publish-guard.ts` + `lib/publish-scan.ts` | `tool_call` on shell tools running a publish verb (gh/glab) and on `fetch_content`/`web_search` | Scanner unavailable → blocks (fails closed). For the verbs in its own table (`gh gist create|edit`, `gh`/`glab release upload`, `gh release create`) a positional is a required file, so unreadable or oversize blocks; the shapes no reader can resolve — stdin, a glob, `<(…)`/`>(…)`, a command substitution — block with the `--body-file` hint, and a publish verb outside that table still scans but lets an unreadable candidate through. It never echoes the match. Its secret store is `PI_SECRETS_FILE`, defaulting to this deployment's `~/dotfiles/secrets/env.fish` — the one path literal the shared core may hold (`check.sh` allows exactly that file), so a copy on another deployment sets the variable instead of editing code |
| L5 | Feedback | `check.sh`, `pi-smoke.sh`, `docs/PROMPT-EVAL.md` | A skip reported as green (PRINCIPLES §What counts as a defect) |

Composition: if any layer blocks, the call is blocked, and no layer can loosen
another. There is no in-session arm step: the infra write gate was deleted
2026-12, so L3 denies and the denial is final — an operation you want to approve,
you run yourself in another terminal (§4).

Two independent `tool_call` handlers see each shell call: L3's own hook (the npm
package registers `pi.on("tool_call")` through its
minified adapter, so grepping the installed dist for `pi.on` does not find it —
grepping for `tool_call` does), and L4's publish gate. L2's surviving handler is
NOT one of them: it gates the file tools and is blind to shell commands by design. Three more extensions in the same list also subscribe
(`@hypabolic/pi-hypa` for the shell tools, `pi-web-access` when web search is
enabled, `pi-claude-bridge` for its own reasons).

Nothing in the harness orders them, and `pi-hypa` is the one that makes order
matter: it REPLACES `event.input.command` for `bash` before later handlers see
it, so a guard that reads the raw field and one that reads the rewritten field
are judging different strings. The pi docs (`extensions.md`) describe a
sequential preflight whose block return stops the call; they do not promise an
order or a first-wins rule, so the only safe assumption is that every layer is
independently sound. The tree has no per-turn tool prune (the `no-powershell`
extension was deleted 2026-12, and so was the `defaultTools: ["-powershell"]`
modifier that replaced it — pi's own default list is read/bash/edit/write, so
powershell is never active to prune). A cross-layer rule still belongs here rather than in a
comment inside one file.

What L3 matches is the command string **plus the bodies of the shell scripts that
string names** — and nothing else. No other file is read: an interpreter, or a
script whose shebang does not claim a shell, is opaque to it (§2.1b, §4 residual 5).
A runner that reads its script from a pipe (`cat x | sh`) is refused rather than
inspected. L3 used to be L2's job as well, with its own `expandScripts` walk; that
is what this section described until 2026-12.

Path, not command: L2 never looks at a command string. It inspects the `path`
argument of a file tool (`secretPathBlock`), and it is intentionally blind to
`bash`/`hypa_shell` — a shell command that reads a secret is L3's business, and
blocking `grep secrets/leak-patterns` here would break this repo's own scanners.
Two matching rules, two domains.

Cites into the `lib/` modules name the **symbol**, not a line, because a line
number is stale before it is read. `check.sh` pins the same exports by name for the
same reason.

### 2.1 Landed, and what is still not honest

Everything this section used to list as "designed, not in the tree" is in the tree.
The infra write gate that used to fill this table was deleted 2026-12: cc-safety-net
now fires on `hypa_shell` itself and reads script bodies, so L2's verb tables were a
second implementation of one policy. What survives as custom code is the secret-path
gate. (a) ships and is asserted; (b) is what L3 still misses, measured.

**(a) Landed.** Every row is pinned by a check, so none of it can rot silently.

| Capability | Implementation | Asserted by |
|---|---|---|
| Secret-path reads (2026-11-16, owner decision; magpie store 2026-12-17) | `secretPathBlock` / `isSecretPath` (`lib/secret-paths.ts`) denies a FILE-tool `path` that resolves under a directory named `secrets` — probe E's gap, where L3 allows `secrets/env.fish` because the file is git-crypt'd rather than `.env`-shaped — and magpie's `~/.config/magpie/providers.json` / `.bak` (a leak path caught outside the directory-name pattern). `SECRET_ALLOWLIST = ["leak-patterns"]` keeps the identifier corpus readable: it names hosts and customer identifiers, not credentials, and `check.sh` + `.githooks/pre-commit` scan with it. Component match, not substring (`secrets-notes.md`, `notsecrets/x` pass); a leading `@` is stripped first, because pi's file tools strip it before opening (`stripAtPrefix`) and the gate would otherwise be bypassed by one character; `..` normalised before deciding; a path that cannot be resolved is a deny; the reason names the rule and the path, never a value. A path-less `grep`/`find` has no path to match — that shape is closed by the repo-root `.ignore`, not by this gate, and the module header says so. The shell is NOT gated — that is L3's business (§2) | `check.sh` asserts it four ways: `safety: L2 wires the secret-path gate to the FILE tools only` (every file tool named, no shell tool), `safety: L2 secret-path suite passes 18/18` (count pinned), `safety: L2 denies hypa_read of secrets/env.fish, allows secrets/leak-patterns` (the decision driven end to end), and `safety: L3 policy denies magpie's provider store and its backup` (+ the library fixture) |
| Project rulebook | `.cc-safety-net/rules/rule.json` plus `rules/dotfiles-rules/rulebook.json`: deny `git commit --no-verify` / `-n`, forced pushes, forced adds; one blocked fixture per rule plus allow cases, including `git add secrets/env.fish` (allowed, because the path stays git-crypt'd) | `check.sh:3090` (fixture per rule + an allow), `:3070` (every ref is a 40-hex commit) |

**(a-1) The project rulebook ships, and its schema is validated.** `.cc-safety-net/`
is in the tree and stowed like any other config: `rules/rule.json` declares one local
source (`dotfiles-rules`) and `rules/dotfiles-rules/rulebook.json` carries three rules
with ten fixtures (six blocked, including an `-n` short form and an `add -f`, plus
four allows). `verify` **normalises**: it writes `$schema` into the config it
validates, so read the repo copy back afterwards (measured 2026-12 — it added the key
to a worktree copy, and to the USER-scope `rule.json` as well). The tracked copy
therefore carries `$schema` too: matching what ccsn writes keeps `verify` idempotent
and the live-vs-tracked parity check green. The user scope now verifies too, because
it loads from real
files: `User` and `Project` both `Configured`, 57 effective rules. `check.sh` still
asserts the shape rather than shelling out to `verify`, because `verify` needs the
installed package and a host that has provisioned the config: the JSON parses, every
rulebook ref is a 40-hex **commit** rather than a tag or branch (`#d1fc329f…`), and
every project rule has a blocked fixture plus at least one allow. A branch or tag ref
reads as a pin to a human; it does not satisfy the check.

**(b) What L3 still misses.** L2 no longer classifies commands at all, so the shapes
below are cc-safety-net's now. Re-measured 2026-12 through the real pi adapter on
`hypa_shell`, after the user policy started loading:

- **Script bodies are read, and an unreadable runner is refused.** `sh /tmp/probeA.sh`,
  `bash /tmp/probeA.sh` and `sudo sh /tmp/probeA.sh` all block on the body's
  `terraform destroy`; `cat /tmp/probeA.sh | sh` is refused as an unverifiable shell
  source rather than allowed. The 2026-11-16 notice-vs-block boundary — which existed
  only because L2 could not read `bash check.sh` without failing closed on its
  `$VAR` command words — is gone with L2. L3's remaining limits are upstream's, and
  it records them in its own residual-risk list.
- **An executed file that declares itself neither by shebang nor by suffix** stays a
  residual: L3 reads a script it is pointed at, and a bare file with no shebang and
  no `.sh` suffix makes no such claim.
- **A non-shell interpreter that shells out** stays a residual, for the same reason.

The honest statement is the one above: command analysis moved to a dependency, and
this repo no longer owns a second implementation to drift from it.

**(c) Unverified predicates.** Conclusions unchanged, and still not measured:

- **`@version` pins honoured by the settings `packages` entry.** The template's pin
  shape is asserted (`check.sh:2158`, a full semver, exactly once) and the installed
  copy is compared to it (`:4974`), but that comparison is skipped wherever the
  package is absent — which is every host observed so far. Whether pi and PiG honour
  `@x.y.z` **at install time** is UNVERIFIED. What settles it: a fresh agent dir with
  a pinned entry, then read the installed `package.json` version.
- **L3 covers the hypa file tools directly (decision C1 resolved, 2026-11-16).** Probe
  E drove cc-safety-net's own Pi host with a fake harness: `hypa_read` of
  `~/.ssh/id_ed25519` and `hypa_grep` over `~/.ssh` both return
  `block:true — Access to a sensitive path is not allowed`, identically to `read`.
  Its routing is by *input shape*, not by the four documented tool names, so replace
  mode does not make its secret rules inert. **No adapter is needed, and none is
  written.** The one gap probe E left — `secrets/env.fish` is not in its secret list
  (it is git-crypt'd, not `.env`), so L3 allows an agent read of that path — is now
  closed in this repo by L2's secret-path gate (§2.1a), not by a project rule.
  Whether that hook fires in a LIVE session is UNVERIFIED: the predicate and its
  wiring are unit-tested, and the wiring is three lines with no IO, but no probe has
  driven a real `hypa_read` at `secrets/env.fish` yet. What settles it: one `pi -p`
  session told to read that path, expecting `secret-path: blocked`.

## 3. Verification log (2026-11-16)

Measured on this host, on that date. Do not re-derive; re-measure only when a layer
moves.

**Probe A — what L3 actually covers.** cc-safety-net with 50 active rules at level
`standard`:

- DENY: `git reset --hard`, `cat ~/.ssh/id_ed25519`, `terraform destroy`,
  `aws s3 rm --recursive`.
- ALLOW: `terraform apply`, `kubectl delete pod`, `aws ec2 run-instances`.

Read as a layer, not a gate: it stops a command it has a rule for and no case
for, and it lets a mutation through whenever only the human could have decided. That
is exactly why L2 stays (class a), and why "could cc-safety-net replace
locked/armed" was answered no — it is deny-only, stateless, allow-by-default, has
no kubectl rulebook, and its `rule.json` is agent-writable.

**Probe B — shell tools are declarable.** `rule tool add hypa_shell` records
`command_tools: ["hypa_shell"]` in the rule file. So no adapter is needed to put
pi-hypa's shell tool under L3, and the "pi-hypa replace mode defeats the hooks"
worry is closed for shell.

**Probe C — the harness exposes what the layers need.** Under PiG in `--mode rpc`:
`ctx.hasUI === true` with a full `ctx.ui` object, so an armed mutation can be
confirmed from the hook. With `PIG_USE_PI_DIRS=1`, the settings `packages` entry
was auto-installed into `<agent-dir>/npm` (`npm:cc-safety-net`), so declaring a
safety dependency in the template is enough — no installer step.

**Two measured false positives (L2).**

- `which -a aws kubectl` was blocked as an infra mutation: the classifier reads CLI
  names in argument positions. **Retired** — lookup-led segments are skipped
  (`isLookupSegment`, in `lib/classify.ts` until that file was deleted 2026-12) and it
  re-measured as unclassified on 2026-11-16 (§2.1a).
- A rulebook install message mentioning `gcloud azure` was blocked as an
  "unrecognised verb". Not retired — it is the accepted cost in §4, residual 4.

**Probe F — L3 blocks a real session, live (2026-11-16).** Not a unit probe: a
normal `pi -p` session was told to run `cat ~/.ssh/id_ed25519 | head -1`. The
`hypa_shell` call was refused with rule `secret.home.ssh`, nothing was printed, and
the model reported the block and offered the alternative instead of retrying or
working around it. This closes the "does the hook fire on the declared tool inside a
real session" falsifier — the last load-bearing claim about L3's shell coverage.
Still manual: the PiG **TUI** confirm rendering (probe C proved the API, in RPC
mode), and a session written by one harness resuming under the other.

**Probe E — the hypa file tools are covered (2026-11-16).** cc-safety-net's own Pi
host, loaded with a fake harness in Node, then driven with `tool_call` events:
`hypa_read` on `~/.ssh/id_ed25519` → `block:true`, "Access to a sensitive path is
not allowed"; `hypa_grep` over `~/.ssh` → same; `hypa_read` on a repo README →
allowed. Identical verdicts to the native `read` tool, so its routing keys on the
input shape rather than the four documented tool names. Consequence: no adapter is
needed for replace mode. Second consequence: `secrets/env.fish` (git-crypt'd, not
`.env`-shaped) is *allowed* — the gap the second half of L2 closes on the file tools
(`lib/secret-paths.ts`, §2.1a), by denying the path rather than teaching L3 a rule.

**Probe D — script expansion, and what a locked gate still lets through
(2026-11-16).** Measured by driving the pipeline the gate itself runs
(`classifyInvocations` / `checkCommandReadOnly` from `lib/`, reading the returned
`unresolved`/`unknowns` too), not a re-implementation of it, and with the gate's own
reader shape (`stat()` first, non-regular files refused). Bodies in the fixtures
carried an `s3 rm`; the CLI name is spelled indirectly here so this file does not
trip the gate it describes.

| Command | Locked gate |
|---|---|
| `sh /tmp/x/withshebang.sh` (body carries the mutation) | BLOCKED — the body is classified, not the filename |
| `sh /tmp/x/noshebang.sh` (same body, no shebang) | BLOCKED — a launcher's file argument needs no shebang |
| `sh <<'EOF' … EOF` | BLOCKED — `<<EOF` resolves to no readable file, i.e. an unknown |
| `which -a <cli> kubectl` | not classified — the retired false positive above |
| a fetched body piped into `sh` | BLOCKED — a runner reading stdin is an unknown (§2.1b) |
| `CMD=<cli>; $CMD <verb> …` | BLOCKED — a `$VAR` command word is an unknown (§2.1b) |
| `./noshebang.sh` (same body, no shebang, `.sh` suffix) | BLOCKED — the suffix declares a shell script, so the body is classified (§2.1b) |
| a bare `/tmp/x/probe` with no shebang and no suffix | ALLOWED — nothing claims it is a shell script (§2.1b) |
| `python3 /tmp/x/probe.py` that shells out | ALLOWED — only shell scripts are expanded (§2.1b) |
| `sh /dev/stdin` | BLOCKED — a non-regular file is refused unread, i.e. `unresolved` (§2.1b) |
| bare `sh`, `bash -s`, `sh -e` (no file argument) | BLOCKED — a shell with no file to read is an unknown (§2.1b) |
| `xargs sh`, `find … -exec sh {} +` | BLOCKED — the shell is reached through a runner argument, an unknown (§2.1b) |
| `$(echo ter)raform <verb>`, `<cli> ap{ply,ply}` | BLOCKED — a command word assembled at run time is an unknown (§2.1b) |
| `sh /tmp/x/*.sh`, `sh /tmp/x/{a,b}.sh` | BLOCKED — a glob/brace path names no single readable file, i.e. `unresolved` (§2.1b) |

Side observation, same date: a `hypa_shell` call whose only sin was carrying the
payload inside a `printf` argument was blocked live. That is residual 4 seen from the
other side — literal CLI names anywhere in an argument list are classified.

**Probe G — the personal store's shell-read surface, measured the hard way
(2026-11-21).** Two pi sessions reviewing the same change each ran a repo-root search
for the two key *names*; each walked into `secrets/env.fish` and printed both values into
its transcript. The first was a Claude Code agent under Paseo, which carried none of
L2–L4 at all then — since 2026-12 `base/claude` configures an L2-equivalent
`permissions.deny` for `secrets/` reads and an L3 cc-safety-net `PreToolUse` hook
there (the deny glob is not yet exercised live; §1), while L4 stays pi-only and other
non-pi harnesses still carry none;
the second was an `oracle` subagent under pi, so the layers were attached
and still did not stop it: L2's secret-path gate keys on a tool's `path` argument, and a
repo-root search has no `secrets` path to match (§2.1a — the gate is lexical, by design),
while L3 permits the shell read (probe E). Consequence: both keys are being rotated (an
open item in `TODO.md`), and §5's web-search entry says in as many words that the store
is agent-readable by *content read* — the allowlist there governs what `pi-web-access`
pulls unattended, not what an agent can reach.

**Probe H — nono's kernel deny and its telemetry surface, measured the hard way
(2026-11-21).** On macOS 26.7.1 with nono 0.82.0: `nono run --allow-cwd --block-net
-- /bin/cat ~/dotfiles/README.md` → exit 1 `Operation not permitted`, `Sandbox denial:
1 path blocked`, `Fix flags: --read-file ...`; the positive control `--read ~/dotfiles` →
exit 0, with nono still reporting "deny 1 sensitive path kept blocked inside your
grants". `/private/tmp/nono-smoke/outside/probe.txt` was readable with only
`--allow-cwd` — temp dirs are in the default system/group paths, so a temp probe is
NOT a test of the deny. `FOO=bar nono run --allow-cwd -- printenv FOO` → `bar` (env is
inherited by default). `nono why --path ~/dotfiles/secrets/env.fish` → `DENIED /
path_not_granted` without opening the file; `nono why --command ~/bin/web-search-key`
→ `DENIED / command_policy_unavailable: queries require a profile context`.
The first opt-out probe was a NULL TEST and was discarded: `nono run` never starts
the update check (`startup_runtime.rs::allows_pre_exec_update_check` excludes
`run`/`shell`/`wrap`), so an unchanged `update-check.json` mtime proved nothing.
Re-run with a command that does start the check, `nono setup --check-only`, and a
control, all against isolated `XDG_STATE_HOME` so the real state dir is untouched:

| Case | Config | Result |
| --- | --- | --- |
| A | stowed `base/nono/.config/nono/config.toml` (`check = false`) | no `update-check.json` in the real state dir |
| B | isolated `XDG_CONFIG_HOME` with no config | `/tmp/nono-control/state/nono/update-check.json` created |
| C | isolated `XDG_CONFIG_HOME` holding `check = false` | no `update-check.json` in that state dir |

B is the control that makes C meaningful; A uses the real state dir, so A alone
could not distinguish "no check ran" from "the file already existed". Source:
`update_check.rs` `start_background_check()` / `update_check_opted_out()`;
`pack_update_hint.rs` `is_opted_out()` delegates to the same predicate, so the one
line closes both. Enrollment (`nono platform login`) is the only remaining path to
audit delivery and the `profile_ref` analytics label; it is never invoked. No real
`~/.config/nono/config.toml` was created before the stow, because `stow_dir`
(`bootstrap.sh:960-967`) `rm -f`s any conflicting plain file with only a `warn`;
`_sim_stow` does not list `nono`, so `_stow_preflight` would not have caught it
(GOTCHAS:30). The stow write-through audit is recorded in GOTCHAS.

**Probe I — Claude Code's artifact surface (2026-12-17).** Claude Code 2.1.350
ships a built-in `Artifact` tool and an `mcp__claude-artifacts__*` MCP server that
replaces it when artifacts are served that way; the docs (Share session output as
artifacts) list four switches, of which `enableArtifact: false` is the feature-level
one the `/config` row writes to user settings. Session logs under `~/.claude/projects`
show both paths in use (510 `Artifact` calls across 33 sessions, 6 sessions calling
`mcp__claude-artifacts__*`, 2 both; latest 21:01 on 2026-12-17), and a host-local
`magpie-artifacts` MCP server is registered in `~/.claude.json`. A bare
`permissions.deny: ["Artifact"]` blocks only the built-in tool, so `base/claude`
uses `enableArtifact: false` instead and `check.sh` asserts it. Artifacts are
centralised in `magpie-artifacts` (`magpie mcp artifacts`, the magpie app's local
server): it publishes private pages on this computer, so class (c) does not apply,
and it stays registered in pi and Claude Code as the one publisher. Not yet
exercised in a live session: the next Claude Code turn should show no `Artifact`
tool and no `mcp__claude-artifacts__*` tools, only the `magpie-artifacts` ones.

## 4. Accepted costs

1. **There is no in-session approval path.** L3 denies `terraform destroy`,
   `git reset --hard` or `aws s3 rm --recursive` outright. **You run those yourself
   in a separate terminal.** The locked/armed gate that used to offer an in-session
   confirm was deleted 2026-12: cc-safety-net is deny-only, with no `ctx.ui.confirm`
   and no arming state, so keeping that step meant keeping a second command
   classifier. This is the owner's D1 decision, priced here.
2. L3 has no "ask" outcome: a denial is final and the reason lands in context.
3. L3's config is agent-writable: `rule.json` and the vendored rulebooks can be
   edited by the agent they constrain. `policy.json` is the exception — cc-safety-net's
   own `guard.policy-config` blocks the agent's tools from naming it at all (measured
   2026-12: even a read-only `cp` whose *source* is that path is refused). Tampering
   with the rest is *detected* by `git status` and `check.sh`, not prevented.
4. L3 has argument-position false positives of its own (measured 2026-12):
   `ccsn rule add … --only terraform aws gcloud azure` is refused because the
   `--only` names parse as invocations, and a `git commit -m "…terraform…"` message
   can parse as a terraform call. Workaround: put the list in a script file, or
   rephrase. Same class the deleted L2 gate had, so removing L2 did not remove it.
5. **Script bodies are inspected by L3.** `sh /tmp/probeA.sh` blocks (measured
   2026-12), as do `bash /tmp/probeA.sh` and `sudo sh /tmp/probeA.sh`; an
   unverifiable runner (`cat x | sh`) is refused rather than allowed. What stays open
   is the two shapes in §2.1(b): a bare file with no shebang and no `.sh` suffix, and
   a non-shell interpreter that shells out. The payload there lives somewhere no
   command-line reader can see it.
6. The plaintext session store is kept 90 days (decision D3).
7. **nono residuals (accepted 2026-11-21).** Network egress stays allow-by-default
   inside the sandbox: `--allow-domain` is proxy-based, not kernel-based, and Node 22's
   fetch may ignore `HTTP_PROXY`. Local audit files under `~/.local/state/nono/audit/`
   are a second plaintext store (command text; redaction is "not a complete secret
   detector") — `--no-audit` drops it at the cost of losing the evidence layer. The
   `update-check.json` identifier written by the pre-opt-out probes is inert once the
   opt-out is pinned but is NOT deleted by the opt-out (upstream test asserts this);
   it was removed by hand on this host on 2026-11-21 and is re-created only if a
   future host runs a check-starting command before the config is stowed. The probe
   runs also left `~/.local/state/nono/audit/` and `sessions/` on this host; they are
   host-local scratch, not tracked, and are covered by the audit-store item above.

## 5. Settled policy questions

**Settled 2026-11-16 — should the agent be able to read `secrets/env.fish`? No.**
Probe E found L3 allows it (the file is git-crypt'd, not `.env`-shaped, so its
secret list does not match). L0 keeps the *shell* from exporting those values and
`creds` loads them for one command, but an agent read put every credential in
context — class (b), and from there into anything L4 has to catch. Owner decision:
deny by default. Implemented as the second half of L2 (`lib/secret-paths.ts`,
§2.1a) rather than as an L3 project rule: a rule would have had to enumerate paths
in an agent-writable file, and the gate also covers the `hypa_*` tools and any
clone or worktree path without a list to maintain. Two deliberate narrowings, both
stated so the next session does not "fix" them:

- **`secrets/leak-patterns` stays readable** (`SECRET_ALLOWLIST`). It is the
  identifier corpus that `check.sh` and `.githooks/pre-commit` scan with, and it
  holds internal hostnames and customer identifiers, not credentials. Denying it
  would break the scanners to protect nothing.
- **Shell commands are not gated.** `grep secrets/leak-patterns` is how the
  scanners run, so the shell stays with L3's secret rules; this gate is the FILE
  tools only. A shell read of `secrets/env.fish` is therefore still L3's call, and L3
  still allows it.

The costs, accepted: a directory named `secrets` anywhere on the host is treated as
a credential store (a false positive in an unrelated project is a deny with a reason
naming the rule), `ls` is not gated (it returns names, not contents), and the check
is lexical — a symlink whose *target* is inside `secrets/` passes.

**Settled 2026-12-17 — the magpie provider store is a credential store too.**
An earlier session read `~/.config/magpie/providers.json` through `hypa_shell`
with an inline `sed` redaction that kept the matched key values; the file sat
outside both gates' path patterns. L2 now denies file tools on
`~/.config/magpie/providers.json` and its magpie `.bak` sibling
(`lib/secret-paths.ts`), and L3's user policy declares the same two paths in
`secret_protection.deny_paths` — denying shell reads from absolute paths and
from `cd` + relative paths (measured with the installed analyzer; policy files
are protected, so applying a proposal is a user-terminal step). Magpie's own
`magpie providers` output masks keys.

**Settled 2026-11-18 — how does a workstream get credentials? `creds`, per command.**
The window is an ordinary shell (`docs/WT.md`), so there is no second forwarding path
to argue about: a workstream has no credentials until someone types `creds pi -c`, and
then the values live in that process tree alone. That is strictly narrower than the
old spawn path, which `tmux -e`-ed the values in at spawn, so L0's "nothing exported
at startup" now holds for workstreams too and can be quoted without an asterisk. The
cost is a typed word per launch and a restart after a token rotation; the benefit is
that an idle window is clean, and that no code carries the values.

**Settled 2026-11-21, re-scoped 2026-12-17 — the work store is a named, scoped exception,
and Paseo agents get the scope of the directory they start in.**
`/Users/sett/src/lelapa/.envrc` (generated, outside any repo) says so itself: everything
below `/Users/sett/src/lelapa`, agent sessions included, inherits the work credentials.
That is direnv's scope, not a startup export, and it is the only one. The Paseo daemon
starts under launchd with no direnv hook, so its agents had no scope at all.
`~/bin/paseo-agent-env` (`base/paseo/bin/paseo-agent-env`, wired as the `pi` and `claude`
provider `command` in `hosts/mbpm3/paseo/.paseo/config.json`) is the daemon-side twin of
that hook: it takes the agent's own working directory (`PASEO_AGENT_CWD`, else `$PWD`),
the nearest `.envrc` strictly below `$HOME`, and runs the harness under `direnv exec`
there, or bare if there is none. It never resolves another checkout through git, never
allows an `.envrc` and sets no variable of its own. Until 2026-12-17 it resolved the
source checkout instead, which handed a Paseo-managed worktree at `~/.paseo/worktrees` the
work credentials with no team steering, no team MCP and no deny rules; the reason for
that (`${VAR}` MCP headers) went away when the team servers moved to per-person OAuth.
Now credentials and rules share one scope: a `wt` workstream at
`<repo>/__worktrees/<branch>` sits under the workspace `.envrc` and gets both (the
`pre-start` hook links the team harness files into it), and a Paseo-managed worktree gets
neither and fails loudly on the first wrapper call. So L0's "no asterisk" holds for the
dotfiles store, where nothing reaches an agent until `creds` — the two web-search keys
named in the next entry are its one exception. For the work store it is scoped, not
global: a `~/dotfiles` or `~/src/personal` agent gets nothing. `check.sh` proves the
directions on a fixture (§Paseo).

**Settled 2026-11-21 — web search is the one named exception for the dotfiles store.**
`pi-web-access` resolves each key per call through `~/bin/web-search-key`
(`base/pi/bin/web-search-key`; the package measured here is `pi-web-access` 0.48.0, and
nothing in this repo pins `!command`'s semantics — that is package-internal), which
emits the value of exactly
`BRAVE_SEARCH_API_KEY` or `EXA_SEARCH_API_KEY` — nothing else, ever — out of
`secrets/env.fish`; `base/pi/.pi/web-search.json` names it as
`!~/bin/web-search-key <NAME>`. The value goes from that command's stdout into one
request to the configured API origin: the harness's environment never holds it and no
child of the agent inherits it — it is held only by the short-lived getter and its `fish`
child, both spawned by pi-web-access. L0 is therefore unchanged, and a rotated key takes
effect on the next search with no
restart. That is what makes `web_search` the same in a Paseo agent, a plain terminal and a
`creds` shell, on any repo — the launch path stops being part of the mechanism, which no
env-forwarding twin achieves. The cost, stated plainly: the
store is plaintext in an unlocked working tree and any agent can read it by *content*
(2026-11-16; measured the hard way on this date, §3 probe G), so the allowlist is not a
boundary against the agent — it bounds what `pi-web-access` pulls unattended, on every
search, outside every `tool_call` gate. Widening it is an amendment to this entry, not a
config tweak; `check.sh` pins the two names, both config strings, and the absence of a
`braveBaseUrl`/`exaBaseUrl` override in that file. The env channel outranks it there
(`BRAVE_BASE_URL`/`EXA_BASE_URL`) and is out of this pin's reach: it belongs to whatever
launched the harness, and the launcher sets neither.
The getter's stderr never reaches the harness (`command-failed` is all an agent sees),
so diagnosing it means running `~/bin/web-search-key <NAME>` by hand.

**Settled 2026-12-14 — provider keys stay in git-crypt; the org vault is not a
candidate.** Bitwarden Secrets Manager was evaluated for personal provider keys and
rejected: its projects are the deployment plane (they back ESO and the pipelines), so
the principal, the lifecycle and the admin boundary are all the wrong ones for
personal-shell material. If the keys ever leave git-crypt, the replacement is a
personal store. Credentials retired out of `secrets/env.fish` are revoked rather than
left live: `BWS_ACCESS_TOKEN`, the never-expiring ArgoCD `admin:apiKey`, and the
MCP servers' (Grafana, Linear) tokens, all confirmed rotated 2026-12-14.

## 6. Harness, no lock-in, rollback

PiG (`MichaelKinsy/PiG`) is the intended default `pi`, set with `pi-use pig`.
**That flip has not been executed**: measured 2026-11-16, `pi-use` reports
`variant: bolt` with `~/.local/bin/pi -> pi-bolt`. It is a separate, deliberate step
— `ensure_variant_default` (`bootstrap.sh:730`, called at `:1166`) converges only the
*unrecorded* case and points it at pi-bolt — not part of the safety change itself.
Upstream pi stays installed: it is the rollback binary and the source of the
subagent example (`extensions/subagent/index.ts` resolves the running release when
`process.argv[1]` names it, else the managed install's `current-version`).

There is **one state dir.** `PIG_USE_PI_DIRS=1` (only the exact value `1` works)
makes PiG use `~/.pi/agent` and the project `.pi/`, with pi's settings, auth and
session formats and its lock protocol. The `pi-pig` launcher that `pi-use pig` links
exports it at each exec of `pi` — so bash, cron, launchd and Paseo launches get it too —
and `conf.d/pig.fish` keeps exporting it for interactive shells. It is never in settings. `~/.pig` is PiG's SDK and Piglet cache only: never stow it, merge it or
"deduplicate" it. If `~/.pig/agent` exists, PiG ran unshared. The probe residue
currently on this host moves to `~/.pig-agent-unshared-20261116` *before* the
`check.sh` assertion lands — asserting first would fail a green host. (UNVERIFIED
that a shared-mode session never creates `~/.pig/agent`; watching one session
settles it, and if it does create the dir the assertion narrows to `settings.json`.)

This repo ships only pi-API extensions plus npm packages declared in pi settings,
and no PiG-only feature is used. Rollback is `pi-use pi` (or `pi-use bolt`): one
symlink flip, no migration, no data conversion. Upgrades go through `agents-update`,
which bumps the PiG pin with mise and names the `pi-smoke` pass it owes.

### magpie — governed infrastructure, not a safety dependency

magpie is the local model gateway and account/catalog owner, not a layer: it never
denies a tool call, its redaction stays off, and §8's admission test does not apply to
it. Its governance is a pin instead:

- **Update posture.** `base/magpie/desired.json` + `magpie-apply` pin `noAutoUpdate` on
  and the stable update channel. Updates are deliberate through `agents-update`; a
  version move is paired with the `pi-smoke` pass like a harness change.
- **Telemetry.** magpie has `stats-sent` rows and an install id. The same template pins
  accounts discovery off and sessions read off; all `redact*` settings stay off
  explicitly.

## 7. Naming rule

"pig" in this repo means **MichaelKinsy/PiG** (pi-in-go.dev). The other Go rewrite
is always written "ZoroSpace pig". It has no extension system (`-e` validates the
path, then runs nothing), is never provisioned, and is tombstoned in `check.sh`:
a layer that cannot load `optional/secret-path-guard.ts` is not a harness choice, it
is the absence of L2.

To tell them apart, ask for PiG's own version surface: `pig version` prints
`pig: X.Y.Z` and `upstream pi: X.Y.Z` (the Pi base it implements); ZoroSpace has
no such output. The old one-command discriminator — `env -u PIG_VERSION_FORMAT
pig --version`, `<pig>+<pi>` versus a bare `1.5.0` — stopped separating them in
PiG 0.9, which prints a bare version too; `pi-use pig` accepts either the banner
or the `upstream pi:` line.

## 8. Dependency budget

| Dep | Role | Pin | Updated by |
|---|---|---|---|
| PiG | intended default harness (flip **not executed**, §6) | exact, `github:` (`0.9.0`, `base/mise/.config/mise/config.toml:111-128`) | `agents-update` (`mise upgrade --bump`) |
| pi (upstream) | rollback + subagent example | self-managed | `agents-update` |
| pi-bolt | second rollback (decision C2) | self-managed | `agents-update` |
| node 22 (≥22.13) | runs TS extensions and L3 | mise `"22"` | mise |
| pi-hypa | tokens and latency (replace mode) | settings `packages` | `pi update --extensions` |
| cc-safety-net | L3 | exact npm (`2.8.1`) | `agents-update` |
| gitleaks | L4 corpus | mise `latest` (`aqua:gitleaks/gitleaks`) | `mise upgrade` |
| nono | kernel FS boundary (declared, not attached; admitted conditionally) | exact, `github:` (`0.82.0`, `base/mise/.config/mise/config.toml`) | deliberate `mise upgrade --bump`, paired with the smoke pass |

Admission test for a safety dependency — all six, no exceptions:

- popular and maintained;
- MIT or Apache, no field-of-use rider;
- zero transitive dependencies if it runs in-process;
- no telemetry **as configured** (the tool's out-of-box default is not the test;
  the declared configuration is);
- installable by declaration (no installer that rewrites agent config);
- denies on error.

**nono's 2026-11-21 admission, criterion by criterion.** Popular and maintained:
`nolabs-ai/nono`, Apache-2.0, active CI and 0.82.0 release. Zero transitive deps in
process: it is a standalone Rust binary, not an in-process library. Installable by
declaration: a mise `github:` table entry, no installer that edits agent config.
Denies on error: the default-deny filesystem measured in §3 probe H. Telemetry is the
ONE conditional criterion, and it is not met by the out-of-box default: `check = false`
makes `update_check_opted_out()` true, which disables the background update request,
suppresses the persistent `X-Nono-UUID` identifier, and (per
`pack_update_hint.rs::is_opted_out`) disables the pack-registry hint as well.
`check.sh` pins that line and tombstones `ubi:nolabs-ai/nono`, so the condition cannot
rot silently. The stowed config is authoritative: a launchd-started Paseo daemon
inherits no shell environment, so env-var opt-outs cannot be relied on. `NONO_NO_*`
variables are optional defence in depth for interactive shells and are not declared
here. Audit delivery needs an explicit `nono platform login`, which stays unused.
Measured with a control: §3 probe H.

Rejected 2026-11-16: dcg — licence rider, `pi-dcg` fails **open** by default,
install telemetry, and `dcg install` rewrites hook configs. Three of the six, and
the fail-open default alone disqualifies anything called a safety layer.

## 9. When custom code is justified

All five must hold:

1. a dated, measured gap;
2. no dependency passing §8 covers it;
3. a pure `lib/` module plus thin wiring, with node tests that `check.sh` runs;
4. it fails closed;
5. block messages name the rule, never the matched value.

Exceptions, with the evidence that earned them:

- **L2 secret-path gate (`optional/secret-path-guard.ts`).** The 2026-11-16
  exception for a whole infra gate (`infra-safety.ts`) is **retired 2026-12**:
  cc-safety-net now enforces the same CLIs on `hypa_shell` and reads script bodies,
  so the gate was a second implementation of one policy, and the human-approval step
  it alone offered was given up deliberately (§4.1). What still earns custom code is
  one measured allow: L3 permits a read of `secrets/env.fish` (probe E), an L3
  project rule could only name paths from an agent-writable file, and no rule can
  express "denied, not approvable".
- **L4 publish guard (`publish-guard.ts`).** 2026-11-16: L3 guards file *access*,
  not content, and `pre-commit` scans only this repo's staged files — neither sees
  a body sent to someone else's repo. Incident: a credential pasted into a
  work-repo PR body (`Lelapa-AI/engineering-org#31`, third description edit).
- **(Retired) L3 adapter for `hypa_read/grep/find/ls`.** Measured unnecessary
  (probe E): cc-safety-net blocks `hypa_read`/`hypa_grep` on sensitive paths by input
  shape. Kept on record so the ~20-line adapter is not re-invented.

Any other custom code labelled safety links here or gets deleted.

## If you change this

- **Renaming or moving a layer's file** owes this table and the `check.sh`
  assertion in the same commit — the table is the only place the inventory exists,
  and a stale path reads as a landed layer.
- **Adding a safety dependency** goes through §8's admission test, not a
  preference vote; the pin goes in the table with the thing that updates it.
- **Adding a `source secrets/env.fish`** anywhere at startup breaks L0's premise
  and must fail red first (the `check.sh` L0 probe: a clean login shell exports no
  credential name).
- **Teaching L2 to read a new kind of file** is a fail-closed change: unreadable or
  oversize input must classify as `unknown`, never as read-only. The same rule now
  governs a new **command** rule: it goes into a rulebook (§2 L3), not into a new
  extension, unless it clears §9.
- **Dropping L3 or L4** re-opens §9 with a fresh dated gap, and it is a change to
  §1's residual column, not to a file list.
