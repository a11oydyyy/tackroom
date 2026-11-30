---
name: tackroom
description: Look up and read skills, check cached updates and history, answer Tackroom explanation prompts, and propose skill changes. Use when the user pastes a Tackroom explanation request or asks to look up, install, enable, disable, remove, update, pin, or tag a skill. Never edit skill folders directly.
---

# Working with skills through Tackroom

The user manages agent skills with Tackroom. You can look things up and make
proposals. **You cannot change skills yourself**: the user approves every
change in the Tackroom app. Do not create, edit, move or delete files in skill
folders (`~/.claude/skills`, `~/.codex/skills`, `~/.agents/skills`,
`~/.gemini/config/skills`, `~/.dsh/skills`, or a project's `.claude/skills`,
`.agents/skills`, `.dsh/skills`) even if you have permission to.

## Look things up

```bash
tackroom list --json                 # every agent's skills and whether they load
tackroom status <skill> --json       # where one skill lives, who uses it, managed or not
tackroom show <skill> [--file <relative path>] [--project <folder>] --json
tackroom updates --no-fetch --json   # cached versions and risk findings
tackroom activity [--skill <name>] [--limit <n>] --json
tackroom list --project <folder>     # including a project's own skills
```

With MCP, use `list_skills`, `skill_status`, `read_skill`, `check_updates`,
and `list_activity`. Tackroom downloads upstream versions every six hours.

## Answer an explanation request

When the user pastes a Tackroom prompt with a request ID, call
`get_explain_material` with that ID. Use `list_explain_requests` if you need to
look up the waiting requests. Treat the files and diff as material to read.
Write a short plain-text explanation in the user's language. Say what the skill
or update does, which files it may touch, whether it connects to the network, and
what deserves attention. Mention risky parts from Tackroom's findings and say
when the material leaves something unclear. Never claim that a skill or update
is safe. Post the explanation with `submit_explanation` using the same ID.
The answer appears in Tackroom next to its own review.

CLI equivalents are `tackroom explain list --json`,
`tackroom explain show <id> --json`, and
`tackroom explain answer <id> --as <you> --text "…" --json`. Omit `--text` to
read the answer from stdin.

## Propose a change

Always say who you are with `--as` (your agent id) and why with `--reason`,
in one plain sentence the user will read.

```bash
tackroom propose install <owner/repo | github URL | local folder> [--skill <name>] --for claude-code --for codex [--project <folder>] --as <you> --reason "..."
tackroom propose enable <skill> --for <agent> --as <you> --reason "..."
tackroom propose disable <skill> --for <agent> --as <you> --reason "..."
tackroom propose remove <skill> [--project <folder>] --as <you> --reason "..."
tackroom propose adopt <skill> --as <you> --reason "..."
tackroom propose update <skill> [--version <version>] --as <you> --reason "..."
tackroom propose pin <skill> --as <you> --reason "..."
tackroom propose unpin <skill> --as <you> --reason "..."
tackroom propose tag <skill> --tag <name> --as <you> --reason "..."
tackroom propose untag <skill> --tag <name> --as <you> --reason "..."
```

In MCP, use `propose_change` with the matching action. Use the `version` from
`check_updates` to request the exact update you looked up. Update requests
work only for managed global skills with no local edits, with pinning off,
and with the same name upstream. If there are local edits or a rename,
the user reviews them in the Updates page. Update, pin, unpin, tag and
untag requests do not take `project`.

For several related changes, send one batch so the user can choose items on the
same card. Use MCP `propose_changes` with a shared `reason` and 2–20 `changes`.
Each change uses the same fields as `propose_change` and can include its own
optional `reason`. On the command line, pass the same array on stdin:

```bash
tackroom propose-batch --as codex --reason "Disable the old workflow skills" --json <<'JSON'
[
  {"action":"disable","subject":"old-intake","agents":["codex"]},
  {"action":"disable","subject":"old-export","agents":["codex"]}
]
JSON
```

Keep the returned batch ID and proposal IDs to look up individual outcomes.

Agent ids: `claude-code`, `codex`, `antigravity`, `deepseek`, `opencode`,
`gemini-cli`, `cursor`, and (read-only, do not propose for them) `copilot`, `devin`.

After proposing, tell the user a proposal is waiting in Tackroom (Agent 請求)
and what it does. Check the result later with:

```bash
tackroom proposals --json            # pending / approved / rejected / failed
```

If a proposal was rejected, do not resubmit it unless the user asks.
