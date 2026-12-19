# magpie-apply — apply the tracked magpie TEMPLATE (providers, routing groups,
# settings, governance and the magpie-artifacts MCP entries) to magpie's own live
# state by driving the magpie CLI, and promote live edits back into the template.
#
# Intent lives in two files, on purpose:
#   $DOTFILES/base/magpie/desired.json    tracked, INTENT only, never read by
#                                         magpie (a non-stowed dir, like secrets/)
#   $DOTFILES/hosts/<host>/magpie.desired.json
#                                         optional per-host overlay, a bare host
#                                         file (host = hostname -s lowercased; not
#                                         a stow package)
#   ~/.config/magpie/providers.json       live, NOT stowed, NOT tracked, written
#                                         by magpie
# magpie owns its data dir: it rewrites providers.json and leaves `.bak` siblings
# behind on every change. A stow symlink from the repo into base/magpie would put
# those writes in a TRACKED file: `git status` dirty after any `magpie provider
# add`, a commit made later sweeping up whatever magpie persisted (`.bak` files
# included), and two hosts pulling the same branch fighting over the same bytes.
# So the live file stays host-local and only magpie writes it; the repo tracks
# intent in the template, and this command drives the CLI to make live match.
#
# Host overlay: `hosts/<host>/magpie.desired.json` replaces WHOLE top-level keys
# for the five template keys (providers, groups, settings, governance, mcp). An
# overlay key replaces the base key entirely; omitted keys inherit base; any other
# top-level key is rejected. Apply and `-n` compare the merged view. `--promote`
# writes each key back to the file it was sourced from: overlay-declared keys go
# to the overlay file, inherited keys to the base template. `MAGPIE_APPLY_HOST`
# overrides the hostname derivation for tests.
#
# Partitive: apply touches only what the template DECLARES, and it never removes
# anything — no provider rm, no fallback clear, no model shrink except by an
# explicit shorter `models` list. Providers live-only (in magpie, absent from the
# template) are left alone. A declared `models` or `fallback` must be a non-empty
# list: `fallback: []` can only mean "clear", and `models=` is NOT a clear —
# magpie removes the field and resets the exposed list to the preset default
# (measured: opencode-zen went 2 → 24 models). So the template check rejects an
# empty list before any magpie call — drop the field to leave live models or
# fallbacks alone, or list what it should have.
#
# Keys never live in the template: `keyEnv` names an env var, resolved from the
# environment FIRST and else from $DOTFILES/secrets/env.fish (a git-crypt locked
# store — the BINARY GITCRYPT magic header — is refused, never parsed; the file
# is only read when a key is actually needed, so a locked repo still converges and
# still dry-runs). A key is passed only when creating a provider:
# `magpie provider add <preset> [<key>] id=<declared id>`; an entry with no
# `keyEnv` (a keyless preset like opencode-zen) is added without a key, and
# secrets/env.fish is not read at all. That argv is briefly visible in `ps` on
# this host — creation is the only place the key appears; rotation is
# `magpie provider set <id> key=…` by hand. Nothing here prints a key, and the
# tail reported from a failed magpie call has the key scrubbed out.
#
# Provider creation passes the declared id: magpie 0.1.6814 honors `id=` (measured
# in a throwaway data dir, both keyless and keyed), so a fresh host lands the
# template id verbatim. Apply still re-reads the live file and stops if the
# declared id is absent, rather than guessing or renaming; the check.sh stub can
# force a different id to prove that path.
#
# Routing groups live in the same magpie-owned providers.json under a top-level
# `groups` list. A declared group fixes its ordered `models` (member refs), name
# and routing — order matters for routing=order spillover, so it is compared as a
# list, not a set. A one-member group is valid (a host with only one subscription
# uses one-member rotate groups). Applying adds an absent group with `magpie group
# add <name> models=… routing=…` and then verifies the slug id magpie made from
# the name; drift goes through one `magpie group set <id>` carrying only changed
# fields. Live-only groups are left alone; apply never removes a group.
#
# Settings and governance are partitive the same way: only the keys the template
# declares are read and set, so a provider-only template makes no settings call at
# all. Settings go through `magpie settings set <key> <value>` (on|off for a switch,
# text, a list as a,b,c or JSON, JSON for an object) and are read back with
# `magpie settings get <key> --json`, which is typed and renders an empty object or
# list as null. Governance is `magpie accounts discovery <on|off>` and
# `magpie sessions read <on|off>`, read back by the same command with no argument.
# Every declared key and value type is validated before any magpie call; keys not
# in SETTING_TYPES / GOVERNANCE_KEYS are rejected rather than guessed at.
#
# `-n` prints the actions and makes no mutating magpie call (one read-only
# `magpie data` query locates the live file, plus the read-only queries above for
# whatever the template declares; no secrets read, so it works with a locked
# store) — exit 1 when anything would change, 0 when live already matches.
#
# Usage: magpie-apply [-n|--dry-run] [--promote]
#   default    make live match the template: add absent providers, set drifted
#              name/models/fallback, set drifted settings and governance keys,
#              register the declared MCP servers in the declared clients
#   -n         report the actions, touch nothing
#              (exits 1 when anything would change, 0 when converged)
#   --promote  the other direction: rewrite the template with LIVE values for
#              every key the template tracks (providers, groups, settings,
#              governance), writing each key back to its source file (overlay
#              keys -> overlay, inherited -> base) and leaving the mcp block as
#              it is. Manual only, never called from bootstrap; live-only
#              providers are reported, not added (their keyEnv cannot be
#              invented), and display-only UI prefs (theme, tray, currency) are
#              not tracked at all
#   -n --promote  print the promote diff, write nothing
# Exit: 0 converged, 1 drift (dry run) or an error, 2 bad argument. No `magpie`
# on PATH is a bootstrap-safe no-op (message, exit 0).

# The decisions and the CLI driving, kept as a helper with explicit paths so
# check.sh can exercise it against throwaway files and a stub `magpie` prepended
# to PATH instead of the real config dir. argv: template, dry (1/0), promote
# (1/0), overlay path ("" for none). The live
# file lives in magpie's own data dir, asked of the CLI once via `magpie data`
# (so a magpie resolving elsewhere — WSL interop — still points at the right
# file), and the repo holding secrets/ is derived from the template path.
function __magpie_apply --argument-names template_path dry_flag promote_flag overlay_path
    set -l py 'import json, os, re, shutil, subprocess, sys, tempfile

template_path, dry_flag, promote_flag, overlay_path = (list(sys.argv[1:5]) + ["", "", "", ""])[:4]
DRY = dry_flag == "1"
PROMOTE = promote_flag == "1"
SQ, DQ, BS = chr(39), chr(34), chr(92)

def die(msg):
    print("magpie-apply: " + msg, file=sys.stderr)
    sys.exit(1)

def show(v):
    s = json.dumps(v, ensure_ascii=False)
    return s if len(s) <= 72 else s[:69] + "..."

def find_repo(path):
    # The template lives at $repo/base/magpie/desired.json, so the repo is in the
    # path the wrapper already resolved; DOTFILES/HOME is only a fallback for a
    # direct helper call from an unusual place.
    tp = os.path.abspath(path)
    tail = os.sep + os.path.join("base", "magpie", "desired.json")
    if tp.endswith(tail):
        return tp[:-len(tail)]
    return os.environ.get("DOTFILES") or os.path.join(os.path.expanduser("~"), "dotfiles")

repo = find_repo(template_path)
secrets_path = os.path.join(repo, "secrets", "env.fish")
base_path = template_path

def load_json(path, what):
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError as exc:
        die("cannot read the " + what + " (" + path + "): " + str(exc.strerror))
    try:
        raw = data.decode("utf-8")
    except UnicodeDecodeError:
        die("the " + what + " " + path + " is not valid UTF-8")
    try:
        return json.loads(raw)
    except json.JSONDecodeError as exc:
        die("the " + what + " " + path + " is not valid JSON (line "
            + str(exc.lineno) + ", col " + str(exc.colno) + ")")

template = load_json(base_path, "template")
if not isinstance(template, dict):
    die("the template " + base_path + " is JSON but not an object"
        + " — fix it in the repo and re-run (the template is the intent, so it is never guessed at)")
ALLOWED_TOP_KEYS = ("providers", "groups", "settings", "governance", "mcp")

def check_top_keys(obj, path, what):
    extra = sorted(k for k in obj if k not in ALLOWED_TOP_KEYS)
    if extra:
        die("the " + what + " " + path + " has unsupported top-level key(s): "
            + ", ".join(extra) + " (want only: " + ", ".join(ALLOWED_TOP_KEYS) + ")")

check_top_keys(template, base_path, "template")
base_template = template
overlay = None
sources = {k: base_path for k in ALLOWED_TOP_KEYS}
if overlay_path and os.path.exists(overlay_path):
    overlay = load_json(overlay_path, "host overlay")
    if not isinstance(overlay, dict):
        die("the host overlay " + overlay_path + " is JSON but not an object")
    check_top_keys(overlay, overlay_path, "host overlay")
    for k in overlay:
        sources[k] = overlay_path
    merged = dict(template)
    merged.update(overlay)
    template = merged
template_path = base_path if overlay is None else base_path + " (merged with " + overlay_path + ")"
providers = template.get("providers")
if not isinstance(providers, list):
    die("the template " + template_path + " has no `providers` list"
        + " — fix it in the repo and re-run")
seen_ids = set()
for entry in providers:
    if not isinstance(entry, dict):
        die("the template " + template_path + " has a provider entry that is not an object: "
            + show(entry))
    for field in ("id", "preset"):
        if not isinstance(entry.get(field), str) or not entry[field]:
            die("the template " + template_path + " has a provider entry without a string `"
                + field + "`: " + show(entry))
    if entry["id"] in seen_ids:
        die("the template " + template_path + " declares the provider id " + entry["id"]
            + " twice — provider ids must be unique")
    seen_ids.add(entry["id"])
    if "name" in entry and not isinstance(entry["name"], str):
        die("the template " + template_path + " provider " + entry["id"]
            + " has a `name` that is not a string: " + show(entry["name"]))
    if "keyEnv" in entry and not (isinstance(entry["keyEnv"], str)
                                  and re.fullmatch(r"[A-Z][A-Z0-9_]*", entry["keyEnv"])):
        die("the template " + template_path + " provider " + entry["id"]
            + " has a `keyEnv` that is not an env var name (want [A-Z][A-Z0-9_]*): "
            + show(entry["keyEnv"]))
    for field in ("models", "fallback"):
        if field in entry and not (isinstance(entry[field], list)
                                   and all(isinstance(x, str) for x in entry[field])):
            die("the template " + template_path + " provider " + entry["id"]
                + " has a `" + field + "` that is not a list of strings: " + show(entry[field]))
    if "fallback" in entry and not entry["fallback"]:
        die("provider " + entry["id"] + ": the template declares an empty `fallback` —"
            + " magpie-apply never clears a fallback; omit the field to leave fallbacks alone"
            + " or list the refs it should have")
    if "models" in entry and not entry["models"]:
        die("provider " + entry["id"] + ": the template declares an empty `models` —"
            + " magpie resets `models=` to the preset default instead of clearing;"
            + " omit the field to leave the exposed models alone or list the models it should expose")

groups = template.get("groups", [])
if not isinstance(groups, list):
    die("the template " + template_path + " has a `groups` that is not a list: "
        + show(groups))
GROUP_ROUTINGS = ("smart", "order", "rotate", "usage", "pace", "weight", "free",
                  "fast", "cheap", "drain", "pace-drain", "expiring", "fit")
seen_group_ids = set()
for entry in groups:
    if not isinstance(entry, dict):
        die("the template " + template_path + " has a group entry that is not an object: "
            + show(entry))
    for field in ("id", "name", "routing"):
        if not isinstance(entry.get(field), str) or not entry[field]:
            die("the template " + template_path + " has a group entry without a string `"
                + field + "`: " + show(entry))
    if entry["id"] in seen_group_ids:
        die("the template " + template_path + " declares the group id " + entry["id"]
            + " twice — group ids must be unique")
    seen_group_ids.add(entry["id"])
    if entry["routing"] not in GROUP_ROUTINGS:
        die("the template " + template_path + " group " + entry["id"]
            + " has routing " + show(entry["routing"]) + " (want one of "
            + ", ".join(GROUP_ROUTINGS) + ")")
    if not (isinstance(entry.get("models"), list) and entry["models"]
            and all(isinstance(x, str) and x for x in entry["models"])):
        die("the template " + template_path + " group " + entry["id"]
            + " needs a non-empty `models` list of member refs: " + show(entry.get("models")))

SETTING_TYPES = {
    "noAutoUpdate": bool, "updateChannel": str, "redact": bool,
    "redactPersonal": bool, "redactKinds": dict, "redactWords": list,
    "redactWordsAnyCase": bool, "redactWordsWhole": bool, "redactShape": bool,
}
GOVERNANCE_KEYS = ("accountsDiscovery", "sessionsRead")
settings = template.get("settings", {})
if not isinstance(settings, dict):
    die("the template " + template_path + " has a `settings` that is not an object: "
        + show(settings))
for skey, sval in settings.items():
    want_type = SETTING_TYPES.get(skey)
    if want_type is None:
        die("the template " + template_path + " declares the setting `" + skey
            + "` which magpie-apply does not track (known: "
            + ", ".join(sorted(SETTING_TYPES)) + ")")
    if not isinstance(sval, want_type):
        die("the template " + template_path + " declares setting " + skey
            + " with the wrong type (want " + want_type.__name__ + "): " + show(sval))
governance = template.get("governance", {})
if not isinstance(governance, dict):
    die("the template " + template_path + " has a `governance` that is not an object: "
        + show(governance))
for gkey, gval in governance.items():
    if gkey not in GOVERNANCE_KEYS:
        die("the template " + template_path + " declares the governance key `" + gkey
            + "` which magpie-apply does not track (known: "
            + ", ".join(GOVERNANCE_KEYS) + ")")
    if gval not in ("on", "off"):
        die("the template " + template_path + " declares governance " + gkey
            + " as something other than an on/off string: " + show(gval))

MCP_CLIENTS = ("pi", "claude")
MCP_EXPOSURES = ("codemode", "deferred", "direct", "hidden")
mcp = template.get("mcp")
mcp_clients, mcp_servers = [], {}
if mcp is not None:
    if not isinstance(mcp, dict):
        die("the template " + template_path + " has a `mcp` that is not an object: "
            + show(mcp))
    mcp_clients = mcp.get("clients", [])
    if (not isinstance(mcp_clients, list) or not mcp_clients
            or any(c not in MCP_CLIENTS for c in mcp_clients)):
        die("the template " + template_path + " has mcp.clients " + show(mcp_clients)
            + " (want a non-empty list of: " + ", ".join(MCP_CLIENTS) + ")")
    mcp_servers = mcp.get("servers", {})
    if not isinstance(mcp_servers, dict):
        die("the template " + template_path + " has an mcp.servers that is not an object: "
            + show(mcp_servers))
    for sname, sentry in mcp_servers.items():
        if not re.fullmatch(r"[a-z][a-z0-9-]*", sname):
            die("the template " + template_path + " has mcp server " + show(sname)
                + " (want [a-z][a-z0-9-]*)")
        if not isinstance(sentry, dict):
            die("the template " + template_path + " mcp server " + sname
                + " is not an object: " + show(sentry))
        if "command" in sentry or "env" in sentry:
            die("the template " + template_path + " mcp server " + sname
                + " must not declare `command` or `env` — apply resolves the command"
                + " from the magpie binary and nothing needs env")
        if not (isinstance(sentry.get("args"), list) and sentry["args"]
                and all(isinstance(a, str) and a for a in sentry["args"])):
            die("the template " + template_path + " mcp server " + sname
                + " needs a non-empty `args` list of strings: " + show(sentry.get("args")))
        if "toolExposure" in sentry:
            te = sentry["toolExposure"]
            if not isinstance(te, dict) or not te:
                die("the template " + template_path + " mcp server " + sname
                    + " has a toolExposure that is not a non-empty object: " + show(te))
            for tool, mode in te.items():
                if mode not in MCP_EXPOSURES:
                    die("the template " + template_path + " mcp server " + sname
                        + " toolExposure " + tool + " is " + show(mode) + " (want one of "
                        + ", ".join(MCP_EXPOSURES) + ")")

def read_live_obj():
    # Missing live file = zero providers (fresh host). A magpie-writable file is
    # never rewritten here, so an unreadable one is reported, not repaired.
    try:
        with open(live_path, "rb") as f:
            data = f.read()
    except FileNotFoundError:
        return {"providers": []}
    except OSError as exc:
        die("cannot read the live file (" + live_path + "): " + str(exc.strerror))
    try:
        obj = json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        die("the live file " + live_path + " is unreadable (" + str(exc)
            + ") — magpie owns it; fix or remove it, then re-run")
    if not isinstance(obj, dict):
        die("the live file " + live_path + " is not a JSON object — magpie owns it")
    return obj

def read_live():
    obj = read_live_obj()
    recs = obj.get("providers", [])
    if not isinstance(recs, list):
        die("the live file " + live_path + " has no `providers` list — magpie owns it")
    return recs

LIVE_FIELDS = (("name", str, "a string"), ("models", list, "a list"),
               ("fallback", list, "a list"))

def index(recs):
    out = {}
    for r in recs:
        if not isinstance(r, dict) or not isinstance(r.get("id"), str):
            continue
        for field, typ, label in LIVE_FIELDS:
            if field in r and not isinstance(r[field], typ):
                die("the live file " + live_path + " provider " + r["id"] + " has a `"
                    + field + "` that is not " + label + ": " + show(r[field]))
        if "models" in r and not all(isinstance(x, str) for x in r["models"]):
            # set() at the compare would raise a raw TypeError on an unhashable item.
            die("the live file " + live_path + " provider " + r["id"] + " has a `models`"
                + " with an item that is not a string: " + show(r["models"]))
        out[r["id"]] = r
    return out

GROUP_LIVE_FIELDS = (("name", str, "a string"), ("members", list, "a list"),
                     ("routing", str, "a string"))

def read_live_groups():
    gs = read_live_obj().get("groups", [])
    if not isinstance(gs, list):
        die("the live file " + live_path + " has a `groups` that is not a list — magpie owns it")
    out = {}
    for g in gs:
        if not isinstance(g, dict) or not isinstance(g.get("id"), str):
            continue
        for field, typ, label in GROUP_LIVE_FIELDS:
            if field in g and not isinstance(g[field], typ):
                die("the live file " + live_path + " group " + g["id"] + " has a `"
                    + field + "` that is not " + label + ": " + show(g[field]))
        if "members" in g and not all(isinstance(x, str) for x in g["members"]):
            die("the live file " + live_path + " group " + g["id"] + " has a `members`"
                + " with an item that is not a string: " + show(g["members"]))
        out[g["id"]] = g
    return out

def setting_value(v):
    # What `magpie settings set` takes: on|off for a switch, the bare text, and
    # JSON for an object or list.
    if isinstance(v, bool):
        return "on" if v else "off"
    if isinstance(v, str):
        return v
    return json.dumps(v, separators=(",", ":"))

def read_setting(key):
    # --json is typed (true/false, numbers, strings); without it a switch prints
    # on/off and text arrives quoted, which cannot be told from a word.
    rc, out, err = magpie(["settings", "get", key, "--json"])
    if rc != 0:
        failed("settings get " + key, rc, err)
    try:
        return json.loads(out)
    except json.JSONDecodeError:
        die("`magpie settings get " + key + " --json` did not print JSON: " + tail(out))

GOV_PROBE = {
    "accountsDiscovery": ("accounts", "discovery"),
    "sessionsRead": ("sessions", "read"),
}

def read_governance(key):
    args = GOV_PROBE[key]
    rc, out, err = magpie(list(args))
    if rc != 0:
        failed(" ".join(args), rc, err)
    if key == "accountsDiscovery":
        # one prose line: account discovery is on, then what it reads
        m = re.search(r"discovery is (on|off)", out)
        if not m:
            die("`magpie accounts discovery` printed no on/off state: " + tail(out))
        return m.group(1)
    # `sessions read` prints one `on|off <agent>` line per agent; none read is off.
    states = [m.group(1) for m in (re.match(r"\s*(on|off)\s+\S", l)
                                   for l in out.splitlines()) if m]
    if not states:
        die("`magpie sessions read` listed no agent state: " + tail(out))
    return "on" if "on" in states else "off"

def group_slug(name):
    # Same slug magpie makes for a group name when it creates the id.
    s = re.sub(r"[^a-z0-9.]+", "-", name.lower())
    s = re.sub(r"\.{2,}", ".", s)
    return s.strip("-.")

LINE = re.compile(r"^\s*set\s+-\w*x\w*\s+([A-Za-z_][A-Za-z0-9_]*)\s+(.*)$")

def fish_value(s):
    s = s.strip()
    if len(s) < 2 or s[0] != s[-1] or s[0] not in (SQ, DQ):
        return s
    body, out, i = s[1:-1], [], 0
    while i < len(body):
        if body[i] == BS and i + 1 < len(body) and body[i + 1] in (SQ, DQ, BS):
            i += 1
        out.append(body[i])
        i += 1
    return "".join(out)

_secrets = None

def read_secrets(var):
    # git-crypt stores ciphertext in the same path, readable as bytes: handing that
    # to the parser would invent a bogus variable at best, so refuse it outright.
    try:
        with open(secrets_path, "rb") as f:
            data = f.read()
    except OSError as exc:
        die("no value for " + var + " in " + secrets_path + ": cannot read it ("
            + str(exc.strerror) + ")")
    if data[:10] == b"\x00GITCRYPT\x00":
        die("no value for " + var + " in " + secrets_path
            + ": it is git-crypt locked — unlock it first: git-crypt unlock")
    out = {}
    for line in data.decode("utf-8", "replace").splitlines():
        m = LINE.match(line)
        if m:
            out[m.group(1)] = fish_value(m.group(2))
    return out

def resolve_key(entry):
    var = entry.get("keyEnv")
    if var is None:
        return None
    val = os.environ.get(var, "")
    if val:
        return val
    global _secrets
    if _secrets is None:
        _secrets = read_secrets(var)
    val = _secrets.get(var, "")
    if val:
        return val
    die("no value for " + var + " (provider " + entry["id"] + "): not in the environment and no"
        + " `set -gx " + var + " ...` line in " + secrets_path + " — add it and git-crypt it in")

def tail(text):
    lines = [l for l in text.strip().splitlines() if l.strip()]
    return " / ".join(lines[-3:])[:300] if lines else ""

def scrub(text, key):
    # magpie should not echo a key, but a failure report is a bad place to learn
    # that it does.
    return text.replace(key, "<key>") if key else text

def magpie(args, key=None):
    try:
        proc = subprocess.run(["magpie"] + args, capture_output=True, text=True)
    except OSError as exc:
        die("cannot run magpie (" + str(exc.strerror) + ") — is it on PATH?")
    return proc.returncode, scrub(proc.stdout or "", key), scrub(proc.stderr or "", key)

def failed(what, rc, err):
    die("`magpie " + what + "` failed (exit " + str(rc) + ")"
        + (": " + tail(err) if err.strip() else ""))

def magpie_dir():
    # magpie owns its data dir; ask the CLI instead of guessing from XDG_CONFIG_HOME.
    rc, out, err = magpie(["data"])
    if rc != 0:
        failed("data", rc, err)
    for line in out.splitlines():
        if line.startswith("files:"):
            d = line[len("files:"):].strip()
            if d:
                if not d.startswith("/"):
                    die("`magpie data` reported a non-POSIX path (" + d + ") — the magpie on"
                        + " PATH is resolving outside this OS (a Windows binary reached"
                        + " through WSL interop?); put the native magpie first on PATH")
                return d
    die("`magpie data` printed no `files:` line"
        + (": " + tail(err) if err.strip() else ""))

def write_atomic(path, text):
    # Temp file in the target directory, then rename: a torn write can never
    # leave a half-written client file for an agent to start on.
    d = os.path.dirname(path) or "."
    try:
        os.makedirs(d, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=d, prefix=".magpie-apply-", suffix=".tmp")
    except OSError as exc:
        die("cannot write " + path + ": " + str(exc))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
    except OSError as exc:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        die("cannot write " + path + ": " + str(exc))

def read_mcp_file(path):
    # MCP client files are host-local and written by the agent itself; a symlink
    # means someone stowed one, and an unparsable one is reported, never rebuilt.
    if os.path.islink(path):
        die("refusing to write " + path + " — it is a symlink; MCP client files are"
            + " host-local and never stowed")
    if not os.path.exists(path):
        return {}
    obj = load_json(path, "MCP client file")
    if not isinstance(obj, dict):
        die("the MCP client file " + path + " is not a JSON object — fix or remove it by hand")
    return obj

live_path = os.path.join(magpie_dir(), "providers.json")

changed = False

def report(msg):
    print("magpie-apply: " + msg)

live = index(read_live())
live_groups = read_live_groups()

if PROMOTE:
    # The other direction: live edits made in the magpie UI become the new tracked
    # intent. Reads live, writes only the template; never touches magpie state.
    new_providers = []
    for entry in providers:
        pid = entry["id"]
        rec = live.get(pid)
        if rec is None:
            continue
        out = {"id": pid, "preset": rec.get("preset") or entry["preset"]}
        if isinstance(rec.get("name"), str) and rec["name"]:
            out["name"] = rec["name"]
        if entry.get("keyEnv"):
            out["keyEnv"] = entry["keyEnv"]
        if isinstance(rec.get("models"), list) and rec["models"]:
            out["models"] = list(rec["models"])
        if isinstance(rec.get("fallback"), list) and rec["fallback"]:
            out["fallback"] = list(rec["fallback"])
        new_providers.append(out)
    new_groups = []
    for gid in sorted(live_groups):
        g = live_groups[gid]
        if gid.startswith("auto/"):
            continue
        routing = g.get("routing")
        members = g.get("members")
        if not isinstance(g.get("name"), str) or not g["name"]:
            die("live group " + gid + " has no name to promote: " + show(g.get("name")))
        if routing not in GROUP_ROUTINGS:
            die("live group " + gid + " has routing " + show(routing)
                + " which the template rejects (want one of " + ", ".join(GROUP_ROUTINGS)
                + ") — change it in the UI or by hand first")
        if not (isinstance(members, list) and members
                and all(isinstance(m, str) and m for m in members)):
            die("live group " + gid + " has no members to promote: " + show(members))
        new_groups.append({"id": gid, "name": g["name"], "models": list(members),
                           "routing": routing})
    new_settings = {}
    for skey, want in settings.items():
        typ = SETTING_TYPES[skey]
        cur = read_setting(skey)
        if cur is None and typ in (dict, list):
            cur = typ()
        if not isinstance(cur, typ):
            die("live setting " + skey + " is " + show(cur)
                + " which is not the template type " + typ.__name__ + " — change it in the UI first")
        new_settings[skey] = cur
    new_gov = {}
    for gkey in governance:
        new_gov[gkey] = read_governance(gkey)
    new = {"providers": new_providers, "groups": new_groups,
           "settings": new_settings, "governance": new_gov}
    if "mcp" in template:
        new["mcp"] = mcp
    changed = False
    for key, idfield in (("providers", "id"), ("groups", "id")):
        olds = {i[idfield]: i for i in (template.get(key) or [])
                if isinstance(i, dict) and idfield in i}
        news = {i[idfield]: i for i in new[key]}
        for iid in news:
            if iid not in olds:
                report("promote: " + key[:-1] + " " + iid + " added")
                changed = True
            elif olds[iid] != news[iid]:
                report("promote: " + key[:-1] + " " + iid + " changed")
                changed = True
        for iid in olds:
            if iid not in news:
                report("promote: " + key[:-1] + " " + iid + " dropped (not in live)")
                changed = True
    for key in ("settings", "governance"):
        olds = template.get(key) or {}
        news = new[key]
        for kk in news:
            if kk not in olds:
                report("promote: " + key[:-1] + " " + kk + " added " + show(news[kk]))
                changed = True
            elif olds[kk] != news[kk]:
                report("promote: " + key[:-1] + " " + kk + " " + show(olds[kk]) + " -> "
                       + show(news[kk]))
                changed = True
        for kk in olds:
            if kk not in news:
                report("promote: " + key[:-1] + " " + kk + " dropped (not in live)")
                changed = True
    for pid in sorted(set(live) - {p["id"] for p in providers}):
        report("promote: live-only provider " + pid + " not promoted — declare it in the"
               + " template by hand if it should be tracked")
    if not changed:
        print("magpie-apply: converged — the template already matches live magpie state ("
              + template_path + ")")
        sys.exit(0)
    # Route each emitted key back to the file it was sourced from: overlay-declared
    # keys belong to the overlay file, inherited keys to the base template.
    updates = {}
    for key, val in new.items():
        src = sources.get(key, base_path)
        updates.setdefault(src, {})[key] = val
    file_objs = {base_path: dict(base_template)}
    if overlay is not None:
        file_objs[overlay_path] = dict(overlay)
    writes = {}
    for src, upd in updates.items():
        old_obj = file_objs.get(src, {})
        merged_obj = dict(old_obj)
        merged_obj.update(upd)
        new_obj = {k: merged_obj[k] for k in ALLOWED_TOP_KEYS if k in merged_obj}
        if new_obj != old_obj:
            writes[src] = new_obj
    if DRY:
        touched = ", ".join(sorted(updates))
        print("magpie-apply: --promote --dry-run — template left untouched (" + touched + ")")
        sys.exit(1)
    for path, obj in writes.items():
        write_atomic(path, json.dumps(obj, indent=2, ensure_ascii=False) + "\n")
    written = ", ".join(writes) if writes else "no files changed"
    rels = " ".join(os.path.relpath(p, repo) for p in writes)
    print("magpie-apply: promoted live magpie state into " + written
          + " — review with: git -C " + repo + " diff " + rels)
    sys.exit(0)

# Preflight group creation before any mutating call: magpie derives a new
# group id from its name and replaces an existing group with that name.
for entry in groups:
    gid, name = entry["id"], entry["name"]
    if gid in live_groups:
        continue
    want_id = group_slug(name)
    if gid != want_id:
        die("group " + gid + " is absent from live, and magpie derives a new group id"
            + " from its name: " + show(name) + " would get id " + want_id
            + " — set the template id to that or add/rename the group by hand")
    for other_id, other in live_groups.items():
        if str(other.get("name", "")).casefold() == name.casefold():
            die("group " + gid + " is absent from live, but live-only group " + other_id
                + " already uses the name " + show(name)
                + " — magpie group add would replace it; rename one by hand")

for entry in providers:
    pid = entry["id"]
    rec = live.get(pid)

    if rec is None and DRY:
        report(pid + " added")
        changed = True
        rec = {}
    if rec is None:
        key = resolve_key(entry)
        add_what = ("provider add " + entry["preset"] + (" <key>" if key else "")
                    + " id=" + pid)
        rc, out, err = magpie(["provider", "add", entry["preset"]]
                              + ([key] if key else []) + ["id=" + pid], key=key)
        if rc != 0:
            failed(add_what, rc, err)
        live = index(read_live())
        if pid not in live:
            # magpie honors id= (0.1.6814 measured), but apply still verifies the
            # declared id landed and stops with what the live file has, rather than
            # guessing or renaming. Upgrade to a rename step if magpie ever drops id=.
            have = ", ".join(sorted(i for i in live if i)) or "no providers"
            die(pid + " is still absent after `magpie " + add_what
                + "` — magpie did not create the declared id; the live file now has: " + have
                + "; rename the provider or the template id by hand")
        report(pid + " added")
        changed = True
        rec = live[pid]

    fields = []
    drifted = []
    if "name" in entry and rec.get("name") != entry["name"]:
        fields.append("name=" + entry["name"])
        drifted.append("name")
    if "models" in entry and set(rec.get("models") or []) != set(entry["models"]):
        fields.append("models=" + ",".join(entry["models"]))
        drifted.append("models")
    if drifted:
        if not DRY:
            rc, out, err = magpie(["provider", "set", pid] + fields)
            if rc != 0:
                failed("provider set " + pid + " " + " ".join(fields), rc, err)
        report(pid + " " + ", ".join(drifted) + " updated")
        changed = True

    if "fallback" in entry and list(rec.get("fallback") or []) != entry["fallback"]:
        if not DRY:
            rc, out, err = magpie(["provider", "fallback", pid] + entry["fallback"])
            if rc != 0:
                failed("provider fallback " + pid + " " + " ".join(entry["fallback"]), rc, err)
        report(pid + " fallback set")
        changed = True

live_groups = read_live_groups()
for entry in groups:
    gid = entry["id"]
    rec = live_groups.get(gid)

    if rec is None and DRY:
        report("group " + gid + " added")
        changed = True
        rec = {}
    if rec is None:
        add_what = ("group add " + entry["name"] + " models=" + ",".join(entry["models"])
                    + " routing=" + entry["routing"])
        rc, out, err = magpie(["group", "add", entry["name"],
                               "models=" + ",".join(entry["models"]),
                               "routing=" + entry["routing"]])
        if rc != 0:
            failed(add_what, rc, err)
        live_groups = read_live_groups()
        if gid not in live_groups:
            # shortcut: group add makes the id from the name; apply only verifies
            # and stops. Upgrade to group set id=… if the template needs an id
            # unrelated to the group name.
            have = ", ".join(sorted(live_groups)) or "no groups"
            die("group " + gid + " is still absent after `magpie " + add_what
                + "` — magpie chose the id from the name, so the live file now has: "
                + have + "; rename the group or the template id by hand")
        report("group " + gid + " added")
        changed = True
        rec = live_groups[gid]

    fields = []
    drifted = []
    if rec.get("name") != entry["name"]:
        fields.append("name=" + entry["name"])
        drifted.append("name")
    if list(rec.get("members") or []) != entry["models"]:
        fields.append("models=" + ",".join(entry["models"]))
        drifted.append("models")
    if rec.get("routing") != entry["routing"]:
        fields.append("routing=" + entry["routing"])
        drifted.append("routing")
    if drifted:
        if not DRY:
            rc, out, err = magpie(["group", "set", gid] + fields)
            if rc != 0:
                failed("group set " + gid + " " + " ".join(fields), rc, err)
        report("group " + gid + " " + ", ".join(drifted) + " updated")
        changed = True

for skey, want in settings.items():
    cur = read_setting(skey)
    # shortcut: --json renders an empty object or list as null, which is the only
    # shape this template declares. Upgrade if a non-empty value ever needs the
    # null-versus-empty distinction.
    if cur is None and isinstance(want, (dict, list)):
        cur = type(want)()
    if cur == want:
        continue
    if not DRY:
        rc, out, err = magpie(["settings", "set", skey, setting_value(want)])
        if rc != 0:
            failed("settings set " + skey + " " + setting_value(want), rc, err)
    report("setting " + skey + " set to " + setting_value(want))
    changed = True

for gkey, want in governance.items():
    if read_governance(gkey) == want:
        continue
    if not DRY:
        # shortcut: sessions read is tracked as one on/off, not per agent — `on`
        # enables the default agent set. Upgrade to per-agent keys if they diverge.
        args = list(GOV_PROBE[gkey]) + [want]
        rc, out, err = magpie(args)
        if rc != 0:
            failed(" ".join(args), rc, err)
    report("governance " + gkey + " set to " + want)
    changed = True

if mcp_clients and mcp_servers:
    which = shutil.which("magpie")
    if not which:
        die("cannot resolve the magpie binary to register the MCP servers")
    cmd = os.path.realpath(which)
    home = os.path.expanduser("~")
    for client in mcp_clients:
        if client == "pi":
            path = os.path.join(home, ".pi", "agent", "mcp.json")
        else:
            path = os.path.join(home, ".claude.json")
        for sname, sentry in mcp_servers.items():
            if client == "pi":
                entry = {"command": cmd, "args": list(sentry["args"])}
                if "toolExposure" in sentry:
                    entry["toolExposure"] = dict(sentry["toolExposure"])
            else:
                # Claude Code has no toolExposure; its stdio shape carries a type
                # and an env map (measured live 2026-12-17).
                entry = {"type": "stdio", "command": cmd,
                         "args": list(sentry["args"]), "env": {}}
            obj = read_mcp_file(path)
            servers = obj.get("mcpServers")
            if servers is None:
                servers = {}
            if not isinstance(servers, dict):
                die("the MCP client file " + path + " has a `mcpServers` that is not"
                    + " an object — fix it by hand")
            cur = servers.get(sname)
            if cur == entry:
                continue
            report("mcp " + client + " " + sname
                   + (" updated" if cur is not None else " added"))
            changed = True
            if not DRY:
                servers[sname] = entry
                obj["mcpServers"] = servers
                write_atomic(path, json.dumps(obj, indent=2, ensure_ascii=False) + "\n")

if not changed:
    print("magpie-apply: converged — live magpie state matches the template (providers.json: "
          + live_path + ")")
    sys.exit(0)
if DRY:
    print("magpie-apply: --dry-run — magpie left untouched (providers.json: " + live_path + ")")
    sys.exit(1)
sys.exit(0)
'
    command python3 -c "$py" "$template_path" "$dry_flag" "$promote_flag" "$overlay_path"
end

function magpie-apply --description 'Apply the tracked magpie template plus host overlay (providers, groups, settings, governance, mcp) to live magpie state, or promote live edits back'
    set -l dry 0
    set -l promote 0
    for arg in $argv
        switch $arg
            case -n --dry-run
                set dry 1
            case --promote
                set promote 1
            case -h --help
                echo 'Usage: magpie-apply [-n|--dry-run] [--promote]'
                return 0
            case '*'
                echo "magpie-apply: unknown argument: $arg" >&2
                return 2
        end
    end

    set -l repo "$HOME/dotfiles"
    set -q DOTFILES; and test -n "$DOTFILES"; and set repo "$DOTFILES"
    set -l template "$repo/base/magpie/desired.json"
    set -l host (command hostname -s | command tr '[:upper:]' '[:lower:]')
    set -q MAGPIE_APPLY_HOST; and test -n "$MAGPIE_APPLY_HOST"; and set host "$MAGPIE_APPLY_HOST"
    set -l overlay "$repo/hosts/$host/magpie.desired.json"

    if not command -q magpie
        echo 'magpie-apply: magpie not installed — skipping'
        return 0
    end

    if not test -f "$template"
        echo "magpie-apply: no template at $template" >&2
        return 1
    end

    if not command -q python3
        echo 'magpie-apply: python3 not found (needed for the JSON compare)' >&2
        return 1
    end

    __magpie_apply "$template" "$dry" "$promote" "$overlay"
end
