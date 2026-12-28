# Gotchas (learnt the hard way)

Reference material — load when debugging a specific issue. Not always-loaded context.

pwt was removed on 2026-11-18, replaced by `wt` (`docs/WT.md`). Mentions of it below are
historical: the incident is still the reason for the surviving rule, so read them as past
tense rather than as a description of live code. File paths, line numbers and check names
inside those bullets are NOT current; the surviving contracts are `docs/WT.md` and
`docs/AGENT-SAFETY.md` §5.

## Neovim

- Headless nvim checks: always `nvim -u NONE --headless ... -c 'qa!'` — the user's init.lua may be broken and block on a prompt; plain `qa` hangs on modified buffers.
- nvim-treesitter v1.0 (`branch = main`, entrypoint `lua/nvim-treesitter/init.lua`): the top-level module exposes ONLY `setup()` and `indentexpr()`. Use `require('nvim-treesitter').setup { ensure_install = { ... } }` — note `ensure_install` (singular, no `ed`). `config.setup` runs the install asynchronously. The old `highlight = { enable = true }` module is gone; use `vim.treesitter.start` in a FileType autocmd instead. Gotcha: the working tree can lag lazy-lock.json after an update — HEAD on the old master lineage while the lockfile pins v1.0 main. Fix: `:Lazy restore`.
- nvim-treesitter v1.0 removed the `nvim-treesitter.configs` module and `ft_to_lang`/`get_parser` from `nvim-treesitter.parsers`. telescope.nvim previewers rely on all three. Fix: a compatibility shim in `treesitter.lua`'s `config()` that injects a `package.loaded['nvim-treesitter.configs']` stub and patches `parsers` with fallback implementations. Must run before telescope loads (treesitter `lazy = false` ensures this).
- Migrating from packer.nvim to lazy.nvim: the old `plugin/packer_compiled.lua` file and `~/.local/share/nvim/site/pack/packer/` directory persist after switching package managers. The compiled loader still runs on every startup and adds old plugins to the runtimepath, causing circular-dependency errors.
- `checkhealth vim.provider` hangs on WSL when `xsel` is installed but no X server is running. Fix: `apt remove xsel` (wsl-clipboard.lua provides clipboard via clip.exe).

## stow lifecycle

- Always use `--no-folding`. Manual stow needs absolute dirs: `stow --restow --no-folding -d "$HOME/dotfiles/base" -t "$HOME" <pkg>`.
- Adding a file to an already-stowed package doesn't symlink it — re-stow (same command).
- Deleting a package leaves dangling symlinks stow can't unstow. Remove by hand first, then re-stow.
- Pre-existing config files from other tools (e.g. `**/.claude/settings.local.json`) create stow conflicts. Merge, remove blocking file, re-stow.
- stow prints "BUG in find_stowed_path" for symlinks it can't own (e.g. WSL's /mnt/c cross-filesystem links). Known noise; bootstrap.sh filters it.
- **Only a file that is ITSELF stowed can dirty the repo — audit new packages on that question.** `--no-folding` makes every stowed directory a real directory, so a file an app creates *beside* a stowed one (`~/.pi/agent/trust.json`, `~/.config/fish/fish_variables`, `~/.pi/agent/sessions/`) lands in `$HOME` as an ordinary untracked file. The hazard is the file that IS a symlink into this repo and gets rewritten through it. Swept 2026-10-21 over all 109 tracked config files; the set that apps rewrite WITHOUT being asked is small and is pi/Claude-shaped:
  - `base/pi/.pi/agent/claude-bridge.json` — notice flags (`startupNoticeShown`, and `askClaudeDeprecationShown`, which has no config to pre-suppress it; one was found this way and reverted). `check.sh` now fails if a `*Shown` flag is committed.
  - `base/claude/.claude/settings.json` — Claude Code's `/config` rewrites the whole file, attribution block and all.
  pi's `settings.json` was on this list and is now CLOSED: the tracked file is the intent-only template `base/pi/.pi/agent/settings.desired.json`, which pi never opens, and the live `~/.pi/agent/settings.json` is a real host-local file — the template is stowed on purpose, the live file must never be (see the pi section).
  - `hosts/mbpm3/paseo/.paseo/config.json` — Paseo's daemon config. Its edits are explicit acts (`paseo daemon config set`, the app's Settings panes), so it is a commit-not-drift file like mise/git below; nothing measured has rewritten it unprompted (mtime unchanged across a 13h session). Three things to know. (1) It is stowed from a host/os layer, not `base/`, because `daemon.listen` and `daemon.hostnames` are machine/network-specific (`hosts/mbpm3`, `hosts/x13yg2`, `hosts/x1eg2`, and the loopback `os/wsl/paseo` copy); a single JSON has no include/override mechanism, so the shared body (agent profiles, provider toggles, cors, relay) is duplicated across those configs — keep them in sync when editing profiles. (2) Stowing it is only safe because the write goes through the symlink IN PLACE — measured 2026-11-17 on a throwaway `--home` with `config.json` linked into a separate dir: `paseo daemon config set app.baseUrl <new>` kept the link and the target file held the new value. That was the CLI writer; the desktop-managed daemon bundles the same server — `private-files.js` in the 0.21.5 `app.asar` calls `realpathSync` before its rename ("Renaming onto a symlink replaces the link, so write to the file it points at") — so a daemon-side write also goes through the link. `check.sh` fails if the live path stops being the stow link. Failure to write is not silent either way: paseo validates the whole file before saving (documented, not measured). (3) `paseo daemon set-password` saves a bcrypt hash into `daemon.auth.password` in this very file (docs: configuration.md → Password authentication), so a password set on the host is one `git add` from the repo in the clear; `check.sh` fails on a hash in that key or anywhere else in the bytes, and stowing also changes the live file's mode: paseo created it `0600` (seen pre-stow) and afterwards it is the checkout mode (0644 under the usual umask — git carries only the exec bit) — a second reason to keep hashes out. Bootstrap cannot be left out of this: the app creates `config.json` on first launch, and `_stow_preflight` counts that plain file as a FATAL conflict (bootstrap aborts before stow's own plain-file handling ever runs), so `_ensure_paseo_config()` moves differing bytes to `config.json.pre-dotfiles-<stamp>` — and drops a byte-identical copy, which is equally fatal and equally safe to drop — BEFORE the preflight. Everything else under `~/.paseo` is runtime state (`agents/`, `projects/`, `schedules/`, `worktrees/`, `daemon.log`, pid, credential keys) and stays untracked; `~/.agents/skills/paseo*` and the `~/.local/bin/paseo` app-bundle symlink are the app's own install (it records ownership in `.paseo-managed-files.json` and rewrites them on update), never stowed. Plugins installed from the Paseo UI are also commit-not-drift: the config schema's top-level `plugins`, `pluginRegistries` and `pluginsEnabled` live in this same stowed `config.json`, so `git diff hosts/<host>/paseo` shows a plugin install and committing it is the promote step. The installed plugin bytes under `~/.paseo/plugins/<id>/<uuid>/` stay untracked app-managed state with host-local UUID paths: on a fresh host, install the same plugins from the registry (`paseo plugin install <owner/slug>`) and commit the rewritten `plugins` block.
  - `os/macos/paseo/Library/Application Support/Paseo/desktop-settings.json` — Paseo's desktop-app settings (`releaseChannel`, notification sound, daemon `manageBuiltInDaemon`/`keepRunningAfterQuit`). Stowed from the os/macos or os/linux layer, not hosts/: none of the four values is per-machine and only the path is OS-specific (`os/macos/paseo` vs `os/linux/paseo-desktop`; `paseo-promote` handles both). The Linux desktop settings are kept byte-identical to `os/wsl/windows/paseo/desktop-settings.json` (check.sh), so after a Linux UI edit update the Windows copy too — `paseo-promote` lists both paths in its worklist. Unlike the daemon config, the app's writer (`desktop-settings.js` in the 0.21.5 `app.asar`) writes a temp file and renames it with NO realpath, so any in-app Settings toggle — or a new `migrations` flag on a future app version's load — replaces the stow link with a plain file and leaves the repo copy stale. Accepted 2026-12-16: `check.sh` fails on the live path once it is no longer the link; recover with `paseo-promote` (base/fish), which copies the live bytes into the repo file, restores the link with stow, and prints the paseo commit worklist. `_ensure_paseo_config` covers it on the bootstrap side: a differing plain file is moved to `desktop-settings.json.pre-dotfiles-<stamp>`, a byte-identical one dropped.
  The rest are edited only by an explicit command, so they are commits, not drift: `mise use` (`base/mise`), `git config --global` (`base/git`), `tt update` recording new image digests (`base/tokentelemetry/.config/tokentelemetry/env.tt`). Everything else — nvim, tmux, alacritty, sesh, ssh, bash — never writes its own config.
  - `base/nono/.config/nono/{config.toml,profiles/agent.json}` — audited 2026-11-21 before stow: `nono setup --check-only`, `nono profile validate --strict`, `nono profile init` (draft to `profile-drafts/`) and `nono run` left both files byte-identical (mtime + SHA-256 unchanged) and the live symlink intact. `profile-drafts/` stays untracked. NB: `stow_dir` (`bootstrap.sh:960-967`) `rm -f`s any conflicting plain `~/.config/nono/config.toml` with only a `warn`, and `_sim_stow` does not list `nono`, so `_stow_preflight` cannot protect a hand-written nono config — add the package to `_sim_stow` before relying on bootstrap to preserve one.
- The repo-root `.gitignore` is an **allowlist for the fish package** (`base/fish/.config/fish/functions/*`, `conf.d/*`, `completions/*` are ignored unless explicitly negated), so a new own-file is silently *untracked*: `git add` stages nothing, warns "The following paths are ignored", and the commit then asserts a file only the author has — CI fails on assertions the author's run cannot see. Negate the path there and let `check.sh` guard it (it covers both the named file and the class: no own file under `fish/functions` may be untracked or ignored). It lives at the repo root, not inside the package, because a `.gitignore` inside a stow package gets linked into the live tree.

## Paseo desktop / tailnet

- **Desktop app is a client only** on WSL and native Linux. Linux settings live at `~/.config/Paseo/desktop-settings.json` (stowed from `os/linux/paseo-desktop`); Windows settings are pushed by `os/wsl/up.sh`. `manageBuiltInDaemon: false` and `keepRunningAfterQuit: false` keep the mise CLI + systemd daemon in charge.
- **Native Linux desktop install** is the pinned `Paseo-0.22.1-amd64.deb` (sha256 `1704993893ce8b3cd9d76267cd703e2d7bc80c3b2d3315d3b5e96ac3685855b1`), installed by `ensure_paseo_desktop_linux` in `bootstrap.sh`. It skips whenever `dpkg-query` says `paseo` is installed: the app's electron-updater owns updates, so bootstrap must never pin or downgrade a live install. Failure is warn-only; manual install is `sudo apt install ./Paseo-<ver>-amd64.deb`.
- **Daemon configs are layer-specific:** `os/wsl/paseo` is loopback-only (`127.0.0.1:6768`) for WSL's Windows client via localhost forwarding; `hosts/x13yg2/paseo` and `hosts/x1eg2/paseo` bind loopback plus their MagicDNS name (`<host>.tailc118c.ts.net:6768`) and list it in `daemon.hostnames` for tailnet orchestration; `hosts/mbpm3/paseo` is the macOS daemon on its MagicDNS name. `os/linux/paseo` ships only the shared systemd --user unit. `daemon.listen` accepts comma-separated `host:port` entries; `check.sh` fails if a non-loopback host there is missing from `daemon.hostnames`.
- **Tailnet orchestration is one-hop and directed.** Connected hosts are per-daemon runtime state in `~/.paseo/hosts.json` (not tracked), and the desktop app's host list is client localStorage (not tracked), so provisioning cannot ship it. On each daemon run `paseo host add <magicdns-name>:<port> --label <host>` (x13yg2: `paseo host add setts-macbook-pro.tailc118c.ts.net:6767 --label mbpm3`; mbpm3: `paseo host add x13yg2.tailc118c.ts.net:6768 --label x13yg2` and `paseo host add x1eg2.tailc118c.ts.net:6768 --label x1eg2`; x1eg2 mirrors x13yg2's two adds), then add the same host under Settings → Hosts → Add host in the app. MagicDNS names are deliberate instead of `100.x` IPs.
- **Tailnet listeners have no daemon password.** Paseo trusts any tailnet peer that can reach ports 6768/6767; a local probe confirms unauthenticated `daemon status` works. Restrict those ports in Tailscale ACLs to the machines/apps that need orchestration (x13yg2, x1eg2 ↔ mbpm3), and do not widen the tailnet exposure without setting a password host-locally via `paseo daemon set-password` (its bcrypt hash goes into `daemon.auth.password` and must never enter the repo). Verify from a non-peer that `/api/health` on the tailnet name is refused.

## ZapFast desktop (Linux)

- **Linux install uses the signed plenty apt repo, not a pinned .deb.** ZapFast is not on Flathub, and its GitHub .deb has no self-updater (only an AppImage is hand-replaced; .deb updates go through its package manager), so a Paseo-style skip-if-installed pin would freeze it. `_ensure_third_party_apt_repos` fetches `https://pkgs.plenty.is/apt/plenty.gpg`, verifies primary fingerprint `B0B95BF2B3E883399AD408210F7B5D50F63E25E8` (same pin as `zapfast.rocks/install`) before writing `/etc/apt/keyrings/plenty.gpg` and `/etc/apt/sources.list.d/plenty.sources`, and `zapfast` rides the linux `wanted` array. mintupdate/apt owns updates — the counterpart of brew's cask and Windows's self-updating MSI. The repo is shared with other Plenty apps (Takt), so mintupdate offers those too. Manual path: `curl -fsSL https://zapfast.rocks/install | sh`.

## git-crypt / GPG

- git-crypt GPG subkey may expire. Use the repository's symmetric key backup as the documented fallback.
- `gpg --export-secret-subkeys` copies the ENCRYPTED stub — no passphrase prompt at export time. The prompt fires on first signing USE on the receiving machine.
- `gpg-agent.conf`'s `pinentry-program` line parser truncates at the first space. Leave it unset on Windows (Gpg4win defaults to its GUI pinentry-qt).
- **`secrets/*.fish` is hand-edited and committed later, so a dirty working copy is normal work-in-progress — never `git checkout --` it without asking.** There is no machine snapshot of an uncommitted edit: mbpm3 has no APFS local snapshots and no Time Machine destination, and a `vi` session leaves no swap file once closed. On 2026-10-14 a 09:16 `vi secrets/env.fish` edit was reverted this way and was unrecoverable. To tell real content from filter noise, decrypt HEAD and compare instead: `git show HEAD:secrets/<f> | git-crypt smudge | cmp - secrets/<f>` — identical means ciphertext-only noise (safe to re-checkout), different means the plaintext really moved. The clean filter is deterministic here, so a reported modification is never *only* a nonce artefact.
- Gpg4win installs to `C:\Program Files\GnuPG\bin\`, NOT `Program Files (x86)`.
- **A leak scan must read `--cached`, never the worktree.** git-crypt decrypts the
  working copy, so the disk holds plaintext that is not published. A whole-tree scan
  of `base/ssh/.ssh/config.d/work.conf` reported internal hostnames and four public
  IPv4s on 2026-10-20 — every blob of that path has been `GITCRYPT` ciphertext since
  2025-04-06, so the report was pure artefact. `git grep --cached` answers "what
  gets pushed"; plain `git grep` answers "what is on this disk" and false-positives
  on every encrypted file. Corollary: the pre-commit hook only sees lines a commit
  ADDS, so an identifier older than its stem is invisible to it — `check.sh`'s
  whole-tree `--cached` scan is that backstop, and it `_skip`s loudly on a locked
  clone instead of reporting a green it cannot back up.
- Gpg4win's `--list-secret-keys` shows a `[keyboxd]` keyring; that's normal.
- **A linked worktree cannot decrypt: git-crypt looks for its key in the WORKTREE's git dir.** Measured 2026-11-17 (Paseo's "New worktree" on this repo, git-crypt 0.8.0): `git worktree add` exited 128 with `smudge filter git-crypt failed` on `base/ssh/.ssh/config.d/git.conf`, and git rolled the worktree back, leaving nothing to inspect. The key lives at `<git-dir>/git-crypt/keys/<name>`; in a linked worktree `<git-dir>` is `.git/worktrees/<n>`, which has no `git-crypt/`. Fix: `base/git/bin/git-crypt-filter` — wired per-clone by `_ensure_worktree_git_crypt_filters()` in bootstrap to BOTH `filter.git-crypt.smudge` and `.clean`, and resolving the main repo's key through the worktree's `commondir`. Four traps: (1) **smudge alone is not enough** — it lets the add succeed and then breaks `git status` in the new tree with the mirrored `clean filter 'git-crypt' failed`, so the rebuild has to cover both directions; (2) `.git/config` is untracked and per-clone, and a bare `git-crypt unlock` writes the plain `"git-crypt"` values back — bootstrap is idempotent for that reason, and `check.sh` pins both entries so the drift fails the suite instead of silently re-breaking `worktree add`; (3) the config names the ABSOLUTE repo path, not `~/bin` through PATH — the shim must be findable whatever PATH the launching process passes git (`git-crypt` itself is still resolved through PATH, exactly as the stock filter config did), so the stowed `~/bin` copy is convention, never the thing git runs; (4) the shim is plain sh with no `.sh` suffix, so `check.sh`'s `bash -n` pass never sees it. Its only real test is the `CHECK_FULL=1` one that creates and removes a throwaway `--detach` worktree and asserts an empty `status` — and that test `_skip`s on a locked clone, so CI cannot cover it. Side effect worth knowing: `pwt <slug>` in this repo should succeed where it used to die at `worktree add` — measured only for the plain `git worktree add <path> -b <branch> --no-track refs/remotes/origin/main` shape Paseo uses, not for pwt's own branch-creating path. `pwt here` keeps its own reasons.
- **Every OTHER git-crypt repo is wired by the `git-crypt` PATH wrapper, not by bootstrap.** `_ensure_worktree_git_crypt_filters` covers only `$DOTFILES`; any other repo (a non-dotfiles deployment's repo was the first live case) gets stock worktree-broken config from `git crypt init`/`unlock`. Fix: `base/git/bin/git-crypt` shadows the system binary on PATH (`~/bin` precedes `/usr/bin`), execs the real one, and after a successful `init`/`unlock` sets BOTH filter directions of that repo to the shim, resolved through `$0`'s stow symlinks so the config always names the canonical absolute path (trap 3). Measured end to end on a throwaway repo (init wiring, lock/unlock re-wiring, `git worktree add` decrypts, empty status) and live on a non-dotfiles deployment repo (a Paseo worktree of `origin/main` decrypts its encrypted env file; dirtying it shows a plain ` M` status — clean direction included). Measured nuances the wrapper's design leans on: `git crypt init` AND `git crypt unlock` both overwrite the filter config with stock values naming the binary they were invoked as (`"git-crypt" ...` when PATH-invoked, the absolute path otherwise) — the wrapper therefore writes the shim config unconditionally after the binary succeeds, so wiring order does not matter. Known limits: a repo unlocked by a process whose PATH skips `~/bin` misses the wiring — the dotfiles clone is repaired by the next bootstrap run (`_ensure_worktree_git_crypt_filters` is dotfiles-only), any other repo must be unlocked again with `~/bin` on PATH or get the two config lines by hand; and named-key filters (`git-crypt-<name>`) stay stock.

## WSL / Windows

- **Paseo on WSL is a WSL daemon plus a Windows GUI client, not a Windows daemon.** Topology: `os/wsl/paseo/.paseo/config.json` (stowed on WSL; native Linux hosts carry their own host-layer daemon config) binds the daemon to `127.0.0.1:6768` with `relay.enabled: false` and no `plugins` block; `os/linux/paseo/.config/systemd/user/paseo.service` (stowed) runs `%h/.local/share/mise/shims/paseo daemon run --home %h/.paseo` (Paseo 0.21.6/0.22.x has no `daemon install`), enabled by bootstrap's `ensure_paseo_daemon()` (`systemctl --user enable --now paseo.service`). The CLI comes from mise entry `npm:@getpaseo/cli` restricted to `os = ["linux"]`; macOS keeps the app-bundled CLI. The Windows app's `%APPDATA%\Paseo\desktop-settings.json` is file-backed and pushed by `os/wsl/up.sh` from `os/wsl/windows/paseo/desktop-settings.json` (`settings.daemon.manageBuiltInDaemon: false`, `keepRunningAfterQuit: false`) before first launch — otherwise the app defaults to running its own Windows daemon on port 6767. That file is rewritten by the app on in-app Settings changes (tempfile+rename, no realpath), so the pushed copy can be overwritten; re-run bootstrap/up.sh to push the repo copy again (restart the app after). Do not stow it on Windows — it is a copy, not a symlink. **The host connection itself is not file-backed:** the renderer stores its host registry in Chromium localStorage under `%APPDATA%\Paseo\Local Storage\leveldb` (key `@paseo:daemon-registry`) — never ship that LevelDB. One-time manual step in the Windows app: **Settings → Hosts → Add host → Direct connection → hostname `localhost`, port `6768`, no SSL/TLS**, then select the host. Verify from Windows with `curl.exe -s -m 5 http://localhost:6768/` (or `/api/health`) and `paseo.cmd status`; from WSL with `paseo daemon status` and `systemctl --user status paseo.service`.
- WSL interop can vanish mid-session (binfmt_misc/WSLInterop disappears). Re-register: `sudo bash -c 'echo ":WSLInterop:M::MZ::/init:PF" > /proc/sys/fs/binfmt_misc/register'`
- Windows-side `git.exe` spawned from WSL cannot read message files in WSL `/tmp` (separate filesystem). Use `/mnt/c/Users/<u>/AppData/Local/Temp/` instead.
- git credential.helper values with spaces need `!\"...\"` quoting (`os/wsl/git/.gitconfig-wsl`); canonical remotes are SSH anyway.
- `gh auth setup-git` appends host-specific `[credential "https://github.com"]` blocks (an absolute mise gh path) into the stowed `base/git/.gitconfig`, dirtying the tree. Push with `git -c credential.helper='!gh auth git-credential' push` instead, or revert with `git show HEAD:base/git/.gitconfig > base/git/.gitconfig` after pushing.

## pi

- pi config spans two roots under `base/pi/.pi/`: `agent/` (settings, extensions, agents, prompts) stows to `~/.pi/agent/`, and `web-search.json` stows to `~/.pi/web-search.json` — a sibling, not inside it.
- **`~/.local/bin/pi` may legitimately point outside `~/.pi/agent`.** `pi-use` (stowed from `base/pi/.local/bin`) flips it between the upstream managed install and pi-bolt; both read the same `~/.pi/agent`. Do not "fix" a link that resolves to `pi-bolt` — check `pi-use status` first. `pi update --self` never touches that symlink (it only writes `install/{staging,releases,current-version}`); what resets it is re-running pi.dev's `install.sh`, which is why `ensure_pi` reads `~/.pi/agent/pi-variant` and leaves a deliberate bolt flip alone. A shared config dir is also a shared **trust** boundary: the bolt binary reads `auth.json`, every transcript and every prompt, so a flip is a credential decision, not only a startup-time one.
- **"pig" in this repo means MichaelKinsy/PiG (pi-in-go.dev) — and the OTHER Go rewrite, `ZoroSpace/pig`, is the impostor.** Two unrelated projects both ship a binary called `pig`. PiG is Pi reimplemented in Go (MIT, the full Pi extension model with TS extensions hosted in a Node child process; its version lives in the mise pin, not here) and is the harness this repo now runs (`pi` on mbpm3 links to it; a WSL host has to be re-pointed by hand — `bootstrap.sh` never overrides a recorded variant, and x13yg2 was re-pointed on 2026-12-19 after bootstrap left its old impostor link in place). `ZoroSpace/pig` (bare version `1.5.0`) has **no extension system**: `-e file.ts` validates the path and then runs nothing. It is never provisioned here, so everything this repo used to assert about "pig" — a separate `~/.pig/agent` tree with its own unseeded `trust.json`, settings/models not shared, no `update` subcommand, `pi-use status` printing `degraded:`, the startup error `interactive project trust selection is not available yet (deferred to the UI batch)` — describes ZoroSpace, and a flip to it silently dropped the safety extensions (`secret-path-guard`) plus `subagent`, `publish-guard`, `usage`, `hypa`, web search and the Claude bridge. `check.sh` tombstones it and `pi-use pig` refuses a binary it cannot identify as PiG. **That identifier changed in PiG 0.9:** up to 0.8 `--version` printed `<pig>+<pi>` (e.g. `0.7.0+1.5.0`) against ZoroSpace's bare `1.5.0`, but 0.9 prints a bare version itself — the impostor's shape — so the banner separates nothing. Identity now comes from `pig version`, whose `upstream pi: X.Y.Z` line names the Pi base the binary implements (0.7.0 and 0.9 both answer it; ZoroSpace has no such surface), and `pi-use pig` accepts the old banner **or** that line. The `env -u PIG_VERSION_FORMAT` trap outlives the banner: with `PIG_VERSION_FORMAT=pi` PiG prints only its Pi base, so a "pig is 1.5.0" reading is an artefact of the variable — and after 0.9 a bare `--version` is no evidence of anything on its own.
- **PiG reaches `~/.pi/agent` only through `PIG_USE_PI_DIRS=1`, and only the exact value `1` enables it.** Shared mode makes PiG read Pi's tree — settings, auth, trust, sessions, extensions — with Pi's own lock protocol, which is what makes the flip a one-symlink change and `pi-use pi` the whole rollback. Any other value counts as unset (`0`, `true`, empty string), and unset means PiG writes its own `~/.pig/agent`: different settings, an unseeded trust store and sessions upstream pi may not resume, all with no error — the stack keeps loading, so nothing looks wrong until a trust prompt or a missing model answers differently. `pi-use pig` therefore links **`pi-pig`**, a launcher that exports `1` at each exec of `pi`, because a fish-only export covered interactive shells while a bash, cron, launchd or Paseo launch ran PiG unshared — with a 401 as the first symptom. (A direct `pig` or `mise exec pig` is still the caller's business; the guarantee is about launches through `pi`.) `conf.d/pig.fish` still exports it for interactive use, and the value is **never in settings**: settings are shared with upstream pi, so a value set there would make the rollback binary think it is PiG. `pi-use status` reports `shared:` from the link shape, not from the caller's environment, and a pre-2026-12 absolute pig link still prints `degraded:` until it is re-flipped.
- **`~/.pig` is PiG's SDK/Piglet cache, not a config dir — never stow it, merge it, or "deduplicate" it into `~/.pi/agent`.** Shared mode still writes `~/.pig` (compiled SDK artefacts and the Piglet cache), so its presence says nothing about which mode ran; the tell for unshared mode is `~/.pig/agent`, which `check.sh` fails on. A symlink between the two trees, or a cleanup pass that removes `~/.pig` as duplicate config, deletes a live root — treat it as cache owned by PiG, and if `~/.pig/agent` appears, move it aside (`~/.pig-agent-unshared-<date>`) rather than merging it.
- **`runtime_unavailable` from PiG means the Node on PATH is older than 22.13 — it is not a broken install.** PiG hosts Pi's TS extensions in a Node child process and refuses to start below 22.13, and the error names no version, so it reads like a packaging fault. Check `node --version` (mise pins `"22"`) before touching the pig pin, and note that the child inherits the PATH of whatever spawned it: a launcher, tmux server or `pi -p` wrapper that prepends an old node reintroduces the failure with the other node still correct in an interactive shell.
- **pi-bolt is the default `pi` binary and is version-pinned, so "plug-n-play" holds only while the trees line up.** It reports `1.4.0 (Pi-Bolt 1.0.9, …)` — pi 1.4.0 compiled ahead of time while upstream pi is 1.5.0. It shares `~/.pi/agent` byte-for-byte, and the whole extension stack was runtime-verified to load (secret-path-guard, subagent, hypa, web access, claude-bridge, `usage` from its own package, plus the four npm packages), so no provisioning exists for it: `ensure_bolt()` converges "installed" and `ensure_variant_default()` the never-recorded choice; `ensure_pi`'s guard stops bootstrap from flipping the host back. `pi update --self` DOES update it in place when it came from the curl installer (signed, replaces the `~/.pi-bolt` tree, `--rollback` available); an npm-installed bolt must be updated with npm. Residual skews: sessions written under 1.5.0 may not resume under bolt (resume under the variant that wrote them, and `pwt` pins included), and the subagent loader resolves upstream's example from `install/releases/<ver>/` — verified working under bolt, and bolt ships its own version-matched `examples/` beside the binary if it ever breaks. Rollback: `pi-use pi`.
 Verified live (2026-11-05): `pi update --self` under bolt prints `Pi-Bolt is already up to date (v1.0.9)` and leaves `~/.local/bin/pi` pointing at `pi-bolt` — so do NOT re-add an `agents-update` refusal for bolt (it was there once and was wrong); only the Go rewrite cannot (PiG has no `update` subcommand; its version is mise's). `pi-use status` prints an `aligned:` line (bolt's pi base and PiG's `PIG_VERSION_FORMAT=pi` base, each against the upstream install) on every run, which is the drift tripwire.
- `pi-hypa` replace mode disables the native `bash`/`read`/`grep`/`find`/`ls` tools.
  Safety extensions (`secret-path-guard`, and L3 on the same tool) intercept `hypa_shell` directly
  and classify the raw command; no wrapper-unwrapping is needed.
- `pi-web-access` is not redundant — Pi core has no native `web_search`,
  `fetch_content`, `source_check`, or `get_search_content` tools.
- **`fetch_content`'s curl-impersonate transport is pinned because the wrapper name embeds the browser version.** `base/pi/.pi/web-search.json` sets `fetchContent.curl: "curl_chrome146"`, resolved from PATH through mise's shim (`github:lexiforest/curl-impersonate`, pinned 2.4.2 in `base/mise`). A missing or renamed wrapper makes every direct page fetch hard-fail with `fetchContent.curl command not found` — pi-web-access does not fall back to Node fetch, and search keeps working, so the break looks partial. Moving the mise pin therefore means renaming the JSON string in the same commit; `check.sh` asserts the pin, the wrapper name, and (where installed) that `curl_chrome146` resolves through mise (shim or activated PATH) into the pinned install — upstream's release binary prints `curl-impersonate/local`, so the version is read from mise's resolution, not `--version`. mise is the single owner: brew's curl-impersonate was installed only for the 2026-12-16 trial and uninstalled, and `Brewfile-base` refuses it back.
- **bolt compiles a `usage` extension in, and `@tmustier/pi-usage-extension` registers the same `/usage`, so bolt dropped the builtin and warned on EVERY invocation.** Measured 2026-11-05 on Pi-Bolt 1.0.9: `pi-bolt --help` and `pi-bolt -p` both print `Warning: Extension package "builtin:usage": … registers command /usage, so built-in extension usage was not loaded` on stderr (stdout stays clean, so scripted parsing was never at risk — it is noise, not breakage). `pi-bolt doctor` lists `builtin:usage` among the compiled-ins; upstream pi 1.4.0/1.5.0 has no such builtin, which decides the fix: the PACKAGE is canonical, because it is the only copy that exists under `pi-use pi` and it is versioned and updated like the rest (confirmed after the change: `--mode rpc` → `get_commands` answers `/usage` from `npm/@tmustier/pi-usage-extension`). Dropping the package instead would buy nothing under bolt (the builtin is undocumented and variant-local, so its parity with the dashboard is unproven) and would lose `/usage` on the rollback path. So the template disables the builtin explicitly (`"extensions": ["-builtin:usage"]`): upstream pi treats an unknown `-builtin:<name>` as a no-op (measured: no warning and the stack still loads in a `-p` run with the key present), so one shared settings file stays correct on both, and `check.sh` parses the template to pin it. The trade-off is no automatic fallback — if the package disappears, `/usage` goes with it — and `extensions` is template-owned (a `pi-bolt config` toggle is reverted by the next apply). A bolt upgrade that compiles in more extensions owes a look at the compiled-in list in `pi-bolt doctor`; the warning only fires on a NAME COLLISION.
- **A `check.sh` fixture that rewrites `$HOME` breaks every mise shim on `PATH`, and it does so cwd-dependently.** mise re-derives its config, data and trust state from `HOME`; under a throwaway one it reads the real `~/.config/mise/config.toml` as UNTRUSTED, and the shim then exits 1 (`mise ERROR … are not trusted`) — or, from another cwd, silently falls back to a *different system binary* (a sandboxed `tmux` answered 3.8 while the managed one is 3.6b), and with `MISE_TRUSTED_CONFIG_PATHS` set it INSTALLED a tool (`mise ✓ tmux@3.7c`) into the throwaway HOME's data dir. Found 2026-11-05 as two red assertions that had nothing to do with the code under test: `tmux list-panes` inside the pwt revive hook returned nothing, and `python3 os.path.realpath` in `migrate_pi_settings_desync` returned nothing, so a relative stow link read as "outside the repo". `check.sh` now resolves the real tool dirs once with the real `HOME` (`mise bin-paths` → `_MISE_REAL_BINS`, exported because the fixtures are child processes, interpolated as `${_MISE_REAL_BINS:+…}` because an empty value would put the CWD first on `PATH` — which is the CI case, where mise is absent); anything else that sandboxes `HOME` must do the same. The tell for next time: a tool "not found" or an empty command substitution that passes when run by hand from a different cwd.
- **`pi update --extensions` is the package-update path and it does not touch the harness.** Measured 2026-11-05 under bolt: it reconciled all four packages (claude-bridge 0.9.3→0.10.0, web access 0.45→0.47, usage 0.10.0→0.10.2, hypa unchanged) through the bun installer the compiled executable carries, i.e. no npm needed, in ~22 s. Pi reads settings at startup, so a RUNNING session keeps the old copies — restart before judging the update. After it, re-check `git status` (releases before 0.13.0 wrote `startupNoticeShown` into the stowed `claude-bridge.json` on their first-run notice, GOTCHAS above) and that the load-bearing paths still work: one `claude-bridge` prompt and one `fetch_content` call.
- **`after_provider_response` never fires for a pre-stream HTTP error, so no status-driven hook can see a provider that is unavailable as a whole.** Measured 2026-10-22 on opencode-go while its subscription was lapsed: every request 403s (`An active OpenCode Go subscription is required to use Go models`) and the only events are `before_provider_headers` → `before_provider_request` → `message_start` → `message_end` → `turn_end`, each attempt carrying the 403 text in `errorMessage`. `after_provider_response` is emitted only once a response streams. The text-driven fallback built on this was deleted with `model-switch.ts` (2026-12); the facts stay because any future availability work depends on them. The first turn survives such an error only because `pi-ai`'s `utils/retry.js` treats `server_error` as retryable — the same file lists `GoUsageLimitError`, `FreeUsageLimitError`, `available balance` and `Monthly usage limit reached` as NON-retryable (its own comment calls them Go subscription limits), so anything that switches provider must ALSO force a continuation, and `continue: true` at `agent_before_settle` is REJECTED at runtime — `Extension error (<boundary>): agent_before_settle requested continuation without runnable model context` — unless the handler also chains an entry, because a continuation is valid only when the projection does not end on an assistant message, which a failed attempt always does (`agent-session.js` `_buildBoundaryContext`). Also measured: `pi.setModel` does not persist `defaultModel` in settings (`agent-session.js` writes it only for `options.persist`, which the extension-facing wrapper never passes) but DOES append a `model_change` to the session, and `pi -c` / `--resume` restores from that; a `session_start` hook fires for EVERY start reason, because pwt re-runs `pi --session-id <sid>` for each workstream window and pi reports that as `startup` rather than `resume`; and `model_select`'s `restore` source is declared but never emitted (1.3.0), so an explicit `--model <twin>` is indistinguishable from a restored model.
- **pi runtime state used to land in a tracked `settings.json`; the tracked file is now intent only, and the live file is host-local.** Selected model, theme, thinking level, `lastChangelogVersion` and the package list are written by pi on every session, so a tracked copy meant a commit made while sessions run swept up whatever the last one selected, and the assertions above (defaultModel, cycle set, kimi tombstone) read a file that moved under them. Now: `base/pi/.pi/agent/settings.desired.json` is the stowed template — INTENT only, no `lastChangelogVersion`, and pi never writes it — while `~/.pi/agent/settings.json` is a real host-local file written by pi and by `pi-settings-apply`, never stowed and never tracked (I1: a session cannot dirty the repo; I2: no cross-host pull conflict on settings; `check.sh` reads the template, so it is valid on a checkout with no live pi state). Never re-stow the live file — that reintroduces exactly this drift. Promote = edit the template and commit; there is no promote command. `pi-settings-apply [-n] [--prune]` then pushes it: the template wins per top-level key EXCEPT `packages`, which stays live-wins when live declares it (a `pi install` is a deliberate act, never silently reverted), and keys present live but not in the template are preserved — which is what makes `lastChangelogVersion` and unpromoted session state safe with no keep-list; `--prune` drops them (exact host == intent), `-n` reports the added/changed/removed keys, touches nothing, and exits 1 on any drift. **Because live wins, the template's `packages` name each package WITHOUT a version**: a template pin cannot replace an entry the live file already declares, so it never reached it and drifted unnoticed (it said `pi-claude-bridge@0.13.0` while 0.13.2 was installed). A FRESH host still installs from the template, so the two pins there are load-bearing: `npm:cc-safety-net@2.8.1` (a safety layer must not move without a reviewable diff; `check.sh` also matches it against the installed copy) and the ponytail `git:` ref (`check.sh` asserts the 40-hex ref). bootstrap runs the migration (removes the old symlink, keeping its bytes) and then applies; `agents-update` applies after a version move. Startup-default hygiene, not a live kill switch: pi reads settings at startup, so a running session neither picks up nor owes a revert. **Residual upstream races are UNCHANGED by this design** — 1.3.0 already locks and merges per top-level key, and same-key LWW, the first write to an absent file, and a non-atomic write that can leave an unparsable file all remain. Mechanism in the function header.
- **pi and claude are not mise-managed** (AGENTS.md, `base/pi/README.md`). `mise uninstall` leaves the shim behind, and a stale shim shadows the real entrypoint: `command -v pi` answers with the shim, which then errors. `ensure_pi` / `ensure_claude` prune it and `check.sh` guards it — but re-check after `mise reshim`, which was observed to resurrect a `pi` shim for a tool with no install at all (`mise which pi` errors; source record not found in mise state or config). A shim for a tool the mise config no longer declares must go.
- Shims are **per-binary, not per-tool** (`2to3` comes from the python install), and they cover installed-but-inactive tools too. So neither shim-name-vs-`mise ls` nor `mise which <bin>` from `$HOME` is a staleness oracle — checking the second way deleted 85 legitimate shims here, and `mise reshim` restored them. Don't sweep shims on a heuristic; prune unused tool *versions* (`mise prune`) instead, and then re-check for pi/claude-class shims.
- pi safety has one axis now: the per-domain write-gate (locked/armed). The session-posture axis (change/check/chat) was deleted 2026-12 with the modes extension — read-only posture is `pi-check`'s `-xt` flag, which removes tools and touches no guard state. Never conflate a tool denylist with a write gate. See `base/pi/README.md`.
- Subagents load the same extensions, so an infra mutation is denied there by L3 exactly as in the parent session. General bash stays unclassified beyond L3's command rules (oracle needs it for diagnosis).
- cc-safety-net false-positives on commit messages: `git commit -m "...terraform..."` parses as a terraform invocation → blocked. Fix: `git commit -F <file>`. The scanner reads the whole command text, not just the first word, so an inline list of a guarded CLI plus any following word (`for t in kubectl k9s …`, a spot-check naming `gcloud`, even `rm`-ing shims in the same line, or `ccsn rule add --only terraform aws gcloud azure`) is likewise parsed as an invocation and refused. Run such loops from a script file, or split the command. This rule outlived the L2 gate that also had it.
- pi agent discovery: the `subagent` tool's `description:` frontmatter is not shown to the model except on an error path. The model learns agents from `APPEND_SYSTEM.md` only.
- pi TS extensions: relative imports need explicit `.ts` extensions (`./classify.ts`) for node --experimental-strip-types.
- **Shared core must be host-agnostic.** `base/pi/.pi/agent/` is copied verbatim to every deployment. Host-specific bridge packages, commands, and overlays belong in the deployment repository, not the shared core. `check.sh` enforces this.
- **Never reintroduce `pi-claude-auth`.** It copied Claude Code's Keychain credential into pi's `auth.json` and re-synced every 5 minutes, so pi and the `claude` CLI held the *same* refresh token — one rotation invalidates the other. Credentials pi owns must never be a hand-me-down from another tool's store.
- **Claude on a Pro/Max plan only works through the bridge; the direct Anthropic provider is third-party-repriced, so no credential for it is kept.** pi's native `/login` → *Anthropic (Claude Pro/Max)* mints a real subscription grant, but any request carrying pi's harness system prompt is treated as a third-party app: `400 … "Third-party apps now draw from your extra usage, not your plan limits"`. Verified A/B: a minimal `--system-prompt` succeeds where pi's normal prompt 400s, so the client is not *categorically* repriced — but that pair does not isolate what the gate keys on (prompt text vs. tool definitions vs. request metadata), so "avoid pi's harness-shaped request" is the working rule, not a mechanism. `pi-claude-auth` hid this by pinning Claude Code's version "for billing header computation" (impersonation); `pi-claude-bridge` is the supported route — it does not forward pi's system prompt verbatim (pi's structured parts are re-projected into Claude Code's own preset) and fails loudly if a forwarded part carries the `docs/custom-provider.md` + `docs/packages.md` pair. Never pin a mode or roster entry to `anthropic/*`, and keep `auth.json` free of an `anthropic` key — it can only 400 or bill extra usage.
- **A stowed config file that the extension writes to dirties the repo.** `pi-claude-bridge` releases BEFORE 0.13.0 recorded `startupNoticeShown` in `claude-bridge.json` when they showed their first-run notice; the dotfile sets `provider.plan` and `askClaude.enabled` so that notice never fires. 0.13.0 only READS the config, so the keys are a legacy guard, and `check.sh` keeps asserting both plus "no `*Shown` flag is staged". Check `git status` after any pi extension upgrade.
- **`~/.claude/settings.json` is stowed from `base/claude/`, so Claude Code's own `/config` writes dirty the repo** — same class as ^. It carries a deliberate `attribution` block (`commit` and `pr` empty, `sessionUrl: false`) because Claude Code's *defaults* are precisely the `🤖 Generated with [Claude Code](https://claude.com/claude-code)` PR footer and the `Co-Authored-By: <model>` commit trailer, and other agents copy that footer out of PR bodies verbatim — one read of a Claude-authored PR body seeded 13 pi-written PR bodies in a lelapa session (2026-10-16/20). Keep the object form: `"attribution": false` hides the same things but releases before 2.1.281 reject the *whole* settings file that holds it, and this file is stowed to every host. Verify with a throwaway PR after upgrading claude — the setting has been reported unreliable upstream.
- **The subagent extension loads pi's example from the active release; it is not vendored.**  pi ships that extension as an example inside its own package, so a copy in the repo drifted silently and needed a re-vendor + re-stamp on every upgrade.  The two non-vendoring routes do not work: `pi install` discovers extensions only through a package manifest or a conventional `extensions/` dir (the example has neither), and a path pinned to `releases/<version>/…` is deleted by pi's release pruning on the next self-update — it keeps only the active and running releases — so it would dangle with no warning (the pin comparison was the only thing making that visible).  The loader takes the release directory from the running script's own path (`process.argv[1]` matching `install/releases/<version>/`) so an in-flight session keeps loading the release it actually runs, and falls back to `~/.pi/agent/install/current-version` for a compiled variant (pi-bolt), which has no such path in its argv — a bolt flip can therefore load a newer example than the binary it runs.  It therefore depends on pi's release layout (`managed-install.json`: `schemaVersion` 1, `layout` releases-v1, `examples/` in the tarball); a layout change fails loudly at extension load, naming the path it tried.  The cost: upstream example churn is no longer gated by a human look, so `agents-update` still owes the pi-smoke / `docs/PROMPT-EVAL.md` pass after a version move.  The example imports `@earendil-works/pi-coding-agent` from the release's own `node_modules`, which is the same absolute path the running pi loads, so one ESM instance in practice — an `instanceof` failure across that boundary is the trigger to revisit the shim.
- **`bootstrap.sh` stopped being interactive because pi's installer `exec`'d pi over itself.** On a first install the upstream installer asks *"Start pi now? [Y/n]"* and on yes runs `exec "$start_pi_path"`: the installer's process *becomes* pi — same PID, so `ps lstart` reports the installer's fork time and pi looks **older** than the install that created it (`managed-install.json`'s mtime is the truth) — it inherits the terminal, and the bootstrap that launched it waits in `do_wait` under that pi session until pi exits. Fix (in `_ensure_self_managed`): pipe the installer's stdout (`curl -fsSL "$url" | "$shell" 2>&1 | cat >&2`) so its `[ -t 1 ] || return 0` guard declines the offer while output stays visible and streaming — and never redirect the installer's **stdin**: `$shell` reads its own script from there, so `</dev/null` feeds it an empty script and the install silently no-ops with exit 0. The installer's node/npm prompt is `/dev/tty`-only but unreachable here — `ensure_pi` runs after `ensure_mise`, so node 22 is already on PATH.
- **Unattended bootstrap:** `sudo -v` in a real terminal first, then `./bootstrap.sh >log 2>&1`. With no tty *and* no cached ticket, `ensure_sudo` returns 1 instead of aborting: the run still completes phase 2/3 (stow, pi/magpie apply, paseo daemon, user-level installers), lists each skipped privileged step (system packages/repos/docker group, `/etc/wsl.conf`, the Paseo desktop `.deb`) and exits 1 — prime a ticket for a complete exit-0 run. A cached ticket gets the keepalive loop too (it used to start only in the password branch, so a ticket-cached run could still lose the ticket mid-`up.sh`). Don't background anything that inherits the pipeline's stdout: `( while sudo -v -n; do sleep 60; done ) &` alongside `./bootstrap.sh | tee log` holds the pipe open, so `tee` never sees EOF and the command never returns even though bootstrap finished minutes earlier — `ensure_sudo`'s own loop is detached (`>/dev/null 2>&1 &`) for exactly that reason, and it exits once bootstrap is gone — liveness is the bootstrap PID *plus* its start time, so a recycled PID cannot leave it renewing a sudo ticket on the host forever (a bare `kill -0` can; the loop is tick-capped as well).

## magpie

- **magpie owns itself like pi and claude.** `ensure_magpie()` runs the upstream installer `curl -fsSL https://usemagpie.ai/install.sh | sh` (every download sha256-checked) through `_ensure_self_managed`: it puts the `magpie` command in `~/.local/bin` (macOS app in `/Applications`; Linux desktop app or terminal build at the same CLI path, the desktop one needing GTK 3 + WebKitGTK 4.1). Bootstrap converges installed-at-all only — the tracked template pins auto-update off and `agents-update` pairs the deliberate upgrade. `apply_magpie` and `ensure_magpie_autostart` still warn and skip when the binary is absent, and `check.sh` fails a live `defaultProvider: magpie` without a magpie on PATH.
- **magpie rewrites the model list in the stowed `base/pi/.pi/agent/models.json` through its symlink whenever the live provider/group set changes, dropping the curated clamps.** Measured twice on 2026-12-17: first after `spread-deepseek-v4.1-flash` was added live, then again after a drill added and removed providers/groups. The file becomes magpie's own full dump — every group including `auto/*`, both providers' model rows, catalog names (`DeepSeek V4.1 Flash 1214 · OpenCode Work`) and catalog limits (1000000 context, 384000 maxTokens) instead of the curated 420k/32k clamps. This is normal magpie behaviour, not a bug: `magpie visible --help` says "the model lists magpie writes into the agents' files", and `docs/STACK.md` documents the write. No setting turns the write off. Three `check.sh` assertions fail on the next run (the `auto/*` ban, the template-group set check, the clamp pins; the direct-provider tombstone still passes), and a live pi serves the unclamped rows until then. Recovery: `git show HEAD:<path> > <path>` and re-apply any uncommitted rows, or `git checkout --` when nothing is staged; then `bash check.sh`. Decision on how to stop the repo going dirty on every group change is in `TODO.md`.

- **Paseo's model list is pi's RPC `get_available_models`, which ignores `enabledModels`.** Measured 2026-12-18: Paseo starts pi in RPC mode and asks `get_available_models`, which in pi returns `modelRuntime.getAvailableSnapshot()` — every model of every registered provider (55 rows: 17 claude-bridge + 32 opencode-go + 6 magpie). `enabledModels` scopes only pi's own picker and cycle, and Paseo's `PiProviderOptionsSchema` has no model filter, so slimming the list needs the `extensions/model-list-trim.ts` extension: an extension registration carrying a `models` array replaces that provider's whole list, and `claude-bridge` has to trim on `session_start` (its package registers after local extensions, and re-registering it validates the config alone — so pass its `api`/`baseUrl`/`apiKey` or the call throws "no api specified"; its `streamSimple` survives via the merge). 2026-12: pi logged out of direct `opencode-go` and its `models.json` block was removed (the rotate groups were renamed to semantic ids `group/<model>`), so that provider registers nothing and the extension trims only claude-bridge: the RPC catalogue is the 5 magpie rows `models.json` declares + 2 claude-bridge = 7 rows (14 before the logout and the `spill-*` removal, measured 55 untrimmed). Also 2026-12: `magpie group remove <id>` removes a group from the CLI even though `magpie group --help` does not list it. `pi --list-models` (no session) still shows all 17 claude-bridge rows.

## macOS

- `bootstrap.sh` must not reload Homebrew-managed launch agents (`homebrew.mxcl.*`).
  `load_macos_launch_agents()` only reloads plists that are symlinks into the
  dotfiles repo (`$DOTFILES`). Homebrew agents are skipped to avoid transient
  `launchctl bootstrap` failures (e.g. colima mid-start) aborting the whole run.
- Colima/Lima injects `Include .../.colima/ssh_config` into `~/.ssh/config`. Pre-empted: base already includes `~/.colima/ssh_config` (harmless when absent).
- **A cask adopts a hand-installed app — no migration needed, but the version goes
  unverified.** Paseo arrived as a GitHub-release dmg before `Brewfile-base`
  declared `cask "paseo"`. `brew bundle` passes `--adopt` for every cask unless you
  give it `--force` (`Library/Homebrew/bundle/installer.rb`), and adoption removes
  the *staged* copy instead of moving the app (`cask/artifact/moved.rb`), so
  `/Applications/Paseo.app` stays put and a running Paseo is not disturbed. What is
  lost: `moved.rb` skips the version/identity comparison for `auto_updates` casks,
  so brew records whatever is installed without checking it. Do not write a
  migration for a plain hand install — adopting it is already the default. The CLI
  at `~/.local/bin/paseo` is a link into that bundle; nothing provisions it
  separately and nothing should stow it.
- `brew bundle` (host Brewfile) can hit 600s timeout when several large casks download. Idempotent — just re-run.
- Docker Desktop uninstall leaves privileged helpers behind. Manual `sudo rm -f /Library/PrivilegedHelperTools/com.docker.socket`.
- `mas`-managed casks need an active Mac App Store session — `brew bundle` fails otherwise.
- Discord brew cask can leave a dangling Caskroom symlink. Fix: `brew reinstall --cask discord`.
- Discord auto-updater caches old versions in `~/Library/Application Support/discord/app-*`. Fix: quit Discord, remove old dirs + updater state files, relaunch.
- Flameshot is a **tap** cask. `homebrew/cask` disabled its `flameshot` cask on
  2026-09-01 (`disable! because: :fails_gatekeeper_check` — upstream ships an
  ad-hoc-signed DMG and won't pay Apple to notarize), so `brew upgrade --cask
  flameshot` no longer works at all and the Brewfile now declares `tap
  "flameshot-org/flameshot"` + `cask "flameshot-org-flameshot", trusted: true` (upstream's own
  tap, pinning the same release digests the disabled core cask did).
  `trusted: true` is not optional — Homebrew 7 refuses to load a cask from an
  untrusted third-party tap, and trust otherwise lives in host-local
  `~/.homebrew/trust.json`. The cask install also carries the download's
  `com.apple.quarantine` xattr onto the .app, and Gatekeeper then kills the app on
  launch (`Killed: 9`, exit 137) — `HOMEBREW_CASK_OPTS=--no-quarantine` does NOT
  strip it (measured 2026-11-13, Homebrew 7.0.14), and `xattr -cr` would also wipe
  `com.apple.provenance`; `ensure_flameshot_quarantine` runs `xattr -dr
  com.apple.quarantine` instead, idempotently. Because both casks install
  `/Applications/Flameshot.app`, `migrate_flameshot_tap_cask` removes the old
  `flameshot` cask before `brew bundle` — skip it and the new install fails; worse,
  the stale Caskroom entry would delete the new app on a later uninstall.
  Re-quarantine is a per-install fact, not a one-time fix: `brew upgrade --cask
  flameshot-org-flameshot` puts the xattr back, and the app is killed again until
  bootstrap's strip runs (or `xattr -dr com.apple.quarantine
  /Applications/Flameshot.app` by hand).

## tmux

- **The `C-w` panel identifies pi panes by TITLE, and Pi-Bolt titles itself `Pi-Bolt - …`, not `π - …`.** Symptom after bolt became the default `pi` on PATH (the pi-use shim): live pi windows vanished from `C-w` entirely (worktree rows survived, because they resolve through `@pwt_sid`/cwd), and the post-restore hook revived nothing, so restored windows came back as bare shells and stayed that way — the silent half, since nothing looks broken until you notice the panel is missing rows. Root cause is a build constant, not a setting: upstream pi's dist has `APP_TITLE = PIBOLT ? "Pi-Bolt" : piConfigName ? APP_NAME : "\u03C0"`, and `pi update --self` replaces bolt's tree wholesale, so it cannot be config'd back to `π`. Measured 2026-11-05 in a real pane: upstream `π - dotfiles` + `pane_current_command=node`; bolt `Pi-Bolt - dotfiles` + `pi-bin`. Fix: the accepted prefixes live as ONE byte-identical `pwt-pi-titles:` marker line in `pwt-pick`, `pwt.fish` and `pwt-revive-restored`, and `check.sh` asserts the three agree and that both halves are present. Two things NOT to "fix" while you are there: `pane_current_command` is not a cross-variant identity (`node` vs `pi-bin`), and `pwt-osc`'s `app=pi` filter is correct for bolt too — the OSC 7501 report carries `app=pi` under both variants (measured), so the state tap, the `!`/`◔`/`x` glyphs and the pushes never broke.

- **A `pipe-pane` shell command is a `strftime(3)` template before it is a format
  string.** tmux runs `format_expand_time` over it (`cmd-pipe-pane.c`), so a literal
  pane id `%3` becomes `3`, and every later `tmux -t 3` silently targets **window
  index 3** with rc 0 — no error, wrong window. Use `#{pane_id}`: it contains no `%`,
  so it survives that pass and is expanded afterwards. The same call exists in 3.4,
  so it is not a version quirk, and any `%` in the string (a path or socket
  containing one) is mangled the same way. The job's stdout and stderr are `dup2`'d
  to `/dev/null`, so a broken tap fails *silently* — redirect inside the command
  string when debugging one.
- **A `pipe-pane` job inherits the server's environment, and that `$TMUX` can be
  stale or absent.** A server started with `-S <private-sock>` still handed its jobs
  the *default* socket, so a job that calls `tmux` should be given `env TMUX=<sock>`
  explicitly (which is also what makes such a job testable). Same class of bug for
  hooks: `run-shell "tmux …"` spawns a client that needs `$TMUX` to find the server
  and quietly clears nothing without it. Write hooks as **tmux commands**
  (`set-hook -g after-select-window 'set-window-option -u @pi_alert'`) — the server
  runs those itself, with no shell and no socket lookup.
- **`set-environment` does NOT reach a pane or a `pipe-pane` job created later.** Both
  inherit the environment tmux was STARTED with (what the creating client had), not the
  live global table: setting a variable and then creating the pane or re-running the
  pipe in the same server leaves it without it — verified directly, twice (a pane's
  `PATH` stayed the startup `PATH`; a session-scoped `set-environment` on the session
  did not reach a window created in it either). So a knob for the tap has to be in the
  client's environment *before* the server starts, or passed in the pipe command itself
  (`pipe-pane … "exec env VAR=value …"`), which is also how check.sh configures the
  notifier. A tmux **user option** is the way to have something changeable at runtime,
  since the tap can read it per report — and `remain-on-exit on` is the way to keep a
  pane (and its `#{pane_start_command}`) around after its command exits, which is how
  the pwt tests survive a machine with no pi installed.
- **`#{window_active}` does not mean "someone is looking at it".** tmux sets that
  flag on the current window of *every* session in the server — including sessions no
  client is attached to, and including a server with no clients at all (verified: a
  detached session's current window still reports `window_active=1`). Gating an alert
  on it as "the user is already watching this" silently suppresses the flag and the
  notification for exactly the cases worth notifying about: a workstream in another
  session's current window, and everything while tmux is detached. Ask the clients
  instead — per `list-clients -F '#{client_tty}'`,
  `display-message -p -c <tty> '#{window_id}'` is that client's current window, so
  comparing it with the pane's own `#{window_id}` answers the real question. No clients
  attached then means nobody is looking, which is when a push is *most* wanted.
- **BSD/macOS `tr` block-buffers its output**: `{ printf a; sleep 1; printf b; } |
  tr a X` writes nothing until EOF, so a `tr`-based stream splitter delivers nothing
  until the process feeding it exits. For a streaming split use
  `perl -e '$| = 1; while (sysread(STDIN,$b,8192)) { … print $b }'`. `stdbuf` is
  GNU-only and unavailable here.
- **`grep -o` is line-based on its INPUT, not just its output.** A TUI draws with
  escape sequences and can go a long time without a newline, so matches sit in
  grep's buffer and never appear; split the stream on ESC first, then match
  `^]7501;.*`. Related: `[^\n]` inside a *single-quoted* pattern is a literal
  backslash and `n`, not a newline class.
- **`pane-focus-in` fires only for a real client.** A detached or probe server never
  fires it, which reads exactly like "my hook is broken". `after-select-window` does
  fire without a client, so wire both (they are idempotent) and test the one that can
  fire. `set-hook` does reject names tmux does not know, so a typo fails at config
  load — but a valid hook that never fires fails silently.
- **Testing a pane tap: a finite emitter proves nothing.** When the feeding process
  exits, its buffered output arrives in one flush, so a *dead* consumer still looks
  like it works — as does a one-shot `printf | consumer`, which pipes EOF
  immediately. Use an emitter that never exits, plus a bounded poll, plus a
  distractor window at the index a mangled pane id would hit, so a wrong-target bug
  is visible instead of landing on the right window by luck.
- **Probes inherit the developer's `TMUX`, so a "private socket" test will still
  write to the live server.** Every `tmux` call inside a probe needs `-S <sock>` or
  `env -u TMUX`; testing a consumer without that put window options on the author's
  real windows.

## fish

- **Overriding `true`/`false` anywhere in the fish config inverts fish's OWN control
  flow — the visible symptom was a theme error on every new shell (2026-11-09).** A
  host-local `functions/false.fish` (`function false; return 0; end`) made each shell
  print `fish_config theme choose: failed to find '[dark]' section (implied by
  $fish_terminal_color_theme) in 'default' theme` plus the `--color-theme=light|dark`
  hint, and left every themeable variable set to nothing (`$fish_color_command` empty,
  i.e. no syntax colouring at all). fish's embedded scripts run `false`/`true` by name
  (`if $flag`, where `$flag` is the string "false"), so a `false` that succeeds takes the
  wrong branch — deterministic in both terminal configurations measured (OSC 11 answered
  and never answered). Two shadows hid it: the host-local `conf.d/fish_frozen_theme.fish`
  (the fish 4.3 migration) re-sets the colours later, so only the message was visible;
  and the message reads like a fish bug, so the advice that file's own header gives
  (delete it to customise your theme) looked like the fix — moving it aside was measured
  to change nothing. Fix: delete the override. `~/.config/fish/functions/` is where to
  look first (fish autoloads a file named after the function, so one file there is one
  sabotaged command), but `function`/`alias` of either name in `config.fish` or `conf.d/`
  does the same; `check.sh` asserts the live config is clean. Anything that needs
  `false` to succeed has to say so locally — `command false` is unaffected, the override
  only wins for the bare name.

## General

- **User-scope agent skills are prompt text that runs with full agent permissions, and the
  obvious fix — copy the skill into this repo — forks code nobody here maintains.** Content in
  git is right only for a skill *written* here. A third-party skill gets a source line in
  `base/skills/.agents/.skill-pins.txt` instead, and `check.sh` accepts a `~/.agents/skills`
  directory only on that basis or when the Paseo app owns it. `docs/SKILLS.md` is the
  contract; `skills-add` and `skills-sync` are the commands. Three traps: nothing reviews what
  a skill SAYS, so read it once when you pin it; `npx skills update -g` has reported "up to
  date" while the same skills sat at two different commits in the lock, so re-add a skill to
  move its pin; and a bare `owner/repo` pin follows the default branch, so two hosts can hold
  different content from one pin — write `@ref` when that matters.

- **A third-party installer can drop a live extension into `~/.pi/agent/extensions/` that no
  repo surface knows about.** `wt config plugins pi install` wrote `worktrunk.ts` there
  (mode 0600, not a stow symlink, untracked, unchanged by any `check.sh` run), and pi loads
  every `*.ts` in that directory — so the file is live with zero review, and a fresh
  machine silently lacks the `wt list` activity markers. Same class as any `pi install` of
  a package that writes an extension file beside the stowed ones. Rule: `git status` in the
  agent dir is the review gate for that directory, and the pin list in
  `settings.desired.json` is what a new host actually gets.

- **Backticks inside a double-quoted `git commit -m "…"` are command substitution.**
  A message containing `` `runs` `` executed `runs` and left a hole in the commit body
  (`sh: runs: command not found`, noticed only by reading the log). Write the message to
  a file and use `git commit -F`, or quote with single quotes — and after committing, read
  `git log -1 --format=%B` once. This bit an otherwise careful session.
- **The shell tool's `raw` mode rejects process substitution.** `diff <(a) <(b)` in raw
  mode is a syntax error, not a diff. Omit `raw` for shell syntax (the rule in the tool
  docs), or write both sides to temp files first. Also: an `edit` whose `oldText` does
  not match fails loudly and changes nothing — retrying it unchanged is the same
  no-unchanged-retry the stopping rules forbid.

- **A fixed `sleep` in a test is a guess about a race; read the code before keeping it.**
  The pwt post-restore hook test had `sleep 0.5` after a call that ends in `exec`, so the
  call was already synchronous and the sleep waited on nothing. It was kept as a cure for
  a flake (2026-10-23) that was never reproduced on demand. Removing it: 35/35 green, a
  no-op mutant still red. Rule: before adding a sleep, find what it waits for; before
  keeping one, check whether the thing it waits for is synchronous.
- bash `${var#...}` tolerates no spaces around the operator.
- `check.sh` `check_has` patterns are line-based grep. Multi-line assertions need `bash -c "... grep -A1 ... | grep -q ..."`. `check_not` is a plain `grep -qE` against the file, so its pattern must be `^-anchored` (or otherwise tight) whenever the file can contain prose that legitimately mentions the thing — a loose substring turns a passing repo into a false failure. Structured files (JSON) are safe unanchored.
- Mosh needs system packages (protobuf, utempter, openssl) — no mise/ubi binary.
- Linux/WSL has no system ssh-agent: `base/fish/.../conf.d/ssh-agent.fish` runs a shared agent on `~/.ssh/agent.sock`. Extend that file, don't add another.
- ssh always forwards LANG/LC_*: macOS/Ubuntu ship `SendEnv LANG LC_*` in `/etc/ssh/ssh_config`, and ssh reads the USER config first then APPENDS the systemwide file's patterns — `SendEnv -LANG` in `~/.ssh/config` runs too early and can't remove them (verified: `ssh -G` still shows `sendenv LANG LC_*`). Bare `SendEnv` is a fatal parse error. Fix: `conf.d/ssh-locale.fish` wraps ssh with `-F ~/.ssh/config`, which makes ssh ignore the systemwide file entirely (`Include` directives inside the user config still work). Caveat: scp/sftp/git exec the ssh binary directly and bypass the wrapper.
- shellcheck runs at `-S warning`; info-level findings are acceptable.
- `gh repo delete` needs the `delete_repo` scope. `gh auth refresh -h github.com -s delete_repo` first.
- VSCodium `--install-extension` emits harmless `DEP0169` warnings. Extensions install fine.
- Electron apps bundle their own Node.js — mise/system Node is never involved in their issues.
- **Before killing a process, walk your own ancestry.** `ps -o pid,ppid,args` up from
  `$$`: a stalled `bootstrap.sh` turned out to be the *parent* of the pi session
  diagnosing it, and killing it took the whole tmux session down with it (a different
  tmux server PID afterwards — the pane was not the only casualty). The mechanism
  matters less than the rule: if the target is in your own ancestry, say what the kill
  would take with it and let the human choose (Ctrl-C in the pane, or an explicit yes)
  instead of reasoning about signal delivery.
- **A probe's shell is not a given.** Commands run through the agent's shell wrapper have
  executed under `sh` (`[[: not found`), which made a bash guard print a confident but
  false "would be skipped" that was nearly acted on. When a probe's answer changes what
  happens next, write it to a file and run it with an explicit interpreter
  (`bash /tmp/probe.sh`), the way the `ensure_sudo` unit harness does.
- **`fzf --preview` runs under `$SHELL`, which is fish here.** A multi-line POSIX
  preview (`n=$(git rev-list …); [ "$n" -gt 0 ] && …`) is a fish *syntax error*, and its
  output lands in the preview pane — so the panel looks broken rather than the snippet
  ("fish: Unsupported use of '='." with the offending line echoed under it). Keep a
  preview to one line that sh, fish and zsh all parse, or put it in a script with its
  own shebang (`base/tmux/bin/pwt-preview`). fzf's shell is inherited, never chosen
  deliberately; the same applies to `execute(...)`.
- **tmux's window formats answer with the ACTIVE pane.** `#{pane_current_path}` in
  `list-windows`, and in `display-message -t <window>`, is the cwd of that window's
  active pane — so a window whose pi sits in a non-active split is invisible to any
  window-keyed lookup. Ask `list-panes -a` and look at every pane. This cost two bugs
  in one session in pwt (the panel's ▸ marker, and the window-identity lookup, where
  the miss would open a second pi on one session id) even though
  `__pwt_window_for` had documented it for months: the lesson is a checklist item, not
  a fact to rediscover.
- **`read` collapses an empty field.** `read -r a b c d` treats a run of IFS whitespace
  as one separator, so a tab-separated record whose middle field is EMPTY shifts every
  later field left (`a<TAB>b<TAB><TAB>c` reads as `a b c`). Emit a placeholder for every
  optional field (a tmux format can: `#{?#{@var},#{@var},-}`), or parse with a
  non-whitespace separator, and pin the wire format and the parser together. pwt-pick's
  pane-id column was appended after a `@pi_state` that can be empty; the tap then
  silently skipped exactly the panes that had no state yet — the untapped ones the
  adoption exists for. In the panel the same collapse read a pane's state as its own
  label, and then sorted by it.
- **git cannot re-include a file from an excluded DIRECTORY.** In an allowlist
  `.gitignore`, `completions/` hides everything beneath it and `!completions/pwt.fish`
  does nothing; the pattern has to be `completions/*` (`functions/*` was written that
  way for the same reason). The fish package has now been bitten three times —
  `functions/`, `conf.d/`, `completions/` — which is why check.sh's allowlist-trap
  check covers all three directories instead of one.
- **A new file in a stowed package is not live until a restow.** `stow` creates links
  for the files that exist when it runs, so adding `completions/pwt.fish` left
  `~/.config/fish/completions/` untouched and the completion did not exist in any
  shell. `bootstrap.sh` does this on a fresh machine; an existing one needs
  `stow --restow --no-folding -d base -t ~ fish`. No test can catch it: the repo copy
  is fine, only the `$HOME` link is missing.
- **fish autoloads a function only from a file NAMED after it.** Three probe helpers
  (the work tooling's `__work_*`; retired 2026-11-25 — it lives in
  `workbench/scripts/auth.sh` now, which has no autoload trap) lived inside
  `work-status.fish`, so `work-login` resolved them to "Unknown command" in any shell
  where `work-status` had not already run — the same shell worked, a fresh terminal did
  not. It stayed hidden because `work-login`'s gates treat an empty probe as "nothing to
  do": it reported "all tools live" while silently checking only az and argocd. One
  function per file; `check.sh` now asserts it statically (a cross-file `__helper` must
  be autoloadable) and dynamically (`functions -q` in a fresh `fish -N`). Note the
  inverse case it does NOT forbid: helpers defined and used inside one file
  (`pwt.fish`'s fourteen `__pwt_*`) are fine, because autoloading that file defines
  them before the entry point runs.
- **`check.sh`'s leak scan reads the INDEX, so a green suite says nothing about unstaged
  edits.** The scan is `git grep --cached` on purpose — those are the bytes that get
  published, and a worktree scan would read git-crypt-decrypted paths as plaintext. The
  consequence is that a stem you just typed in the editor is invisible to it until you
  `git add`. Measured 2026-11-17: two comment lines naming work repos went into the
  worktree, the suite reported "499 passed, 0 failed", and the **pre-commit hook** blocked
  the commit instead, because the hook scans what is staged. Staged, the in-suite scan
  would have caught them — the stems file matches those repo names — but it never ran in
  that state, so treat that half as inference rather than measurement. Rule: stage before
  trusting a green suite, or treat the hook as the gate and the suite as the regression
  check. Same family as the header's warning about worktree scans, opposite direction.
- **`check.sh` run from a linked worktree reports four reds that are only the path.**
  Measured 2026-12-09 from `~/.paseo/worktrees/<id>/<slug>`: 609 passed / 4 failed, and the
  same commit ran 613 / 0 from `~/dotfiles` minutes later. `DOTFILES` is the script's own
  directory, but every stowed link on this host resolves into the canonical clone, so three
  live-path assertions cannot match a worktree's `$DOTFILES`: both
  `git-crypt: … filter is the worktree shim` entries (the config stores the ABSOLUTE repo
  path, §git-crypt trap 3), `pi-use: stowed live at ~/.local/bin/pi-use`, and `paseo: live
  ~/.paseo/config.json is still the stow link`. Do NOT "fix" it by re-pointing `DOTFILES` at
  the common dir: the file assertions must keep reading the worktree, or a branch's own edits
  go untested. Either run the gate from the canonical clone before pushing, or read those
  four by name and treat CI as the gate.
