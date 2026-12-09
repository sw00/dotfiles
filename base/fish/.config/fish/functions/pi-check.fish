# pi-check — start pi in the read-only posture the /check mode used to provide.
#
# Why this exists: the modes extension (optional/modes/index.ts) reproduced two
# things pi already has — a model selector and a tool denylist — in 196 lines,
# plus a 213-line read-only shell allowlist. The allowlist was the only part with
# no flag equivalent, and it duplicated L2's shell predicate. Both are gone; this
# alias is the flag form of the tool gate.
#
# What is kept: `-xt` is a denylist over the inherited default set, so `read` and
# `bash` stay active. That matters — pi renders the <skills> section only while a
# builtin read or bash is active (measured 2026-12: `-xt read,bash` drops the
# block, `-xt read` keeps it). `AskClaude` is listed because it accepts
# `mode: "full"`.
#
# What is lost, and accepted: this is per-invocation, not session-persistent, so
# there is no `[CHECK MODE]` prompt framing and no mid-session toggle. It also says
# nothing about infrastructure: `aws`/`terraform`/`gcloud` mutations are denied by
# L3 (cc-safety-net) on `hypa_shell` and `bash` alike, so there is no separate arm
# step to avoid — see docs/AGENT-SAFETY.md §2 L3. Use Ctrl+P for the /chat model.
#
# Usage: pi-check [pi args...]
function pi-check --description 'Start pi read-only (no edit/write/AskClaude/subagent)'
    command pi -xt edit,write,AskClaude,subagent $argv
end
