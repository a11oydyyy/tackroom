# Changelog

## 0.2.1

- Sort the skill list by name, date added, date modified or usage, in either direction, from the button next to search. Pinned skills stay on top.
- After an install, the list scrolls to the new skills and lets them stand out for a moment while the rest steps back.
- A fresh GitHub install can be compared with its upstream version right away, even offline. Update downloads check that a cached source still points at the address it was made for and only fetch the files needed.
- Buttons in the floating bar and toolbars no longer show a second, square hover box.
- MCP switches for Claude Code and Codex: turn a server on or off per agent, copy it to the other agent, or paste a new one and add it to both at once. One preview shows only the entry being changed; every change can be undone from History. Keys go to the macOS Keychain, and agents start keyed servers through `tackroom mcp run <id>`. Claude Code settings are changed only through its own command line.
- Skill page: agents are shown as tiles that light up when the skill is on for them, with paths in the hover note; the health check joins the other notices and the Details card; 已管理 / 未管理 uses the same check mark as the list; more than five tags fold into “+N”.
- One filter in the floating bar (全部 · 需留意 · 未管理 · 僅限指定) replaces the second row of filters above the list; the selection's color blends as it slides.
- The folder and “⋯” actions sit in one small toolbar; the “⋯” menu is grouped with icons and includes 取得 agent 說明.
- Interface text rewritten in a more formal tone throughout, in all three languages.
- The sidebar list no longer scrolls under the window controls.
- For contributors: AGENTS.md and an isolated test sandbox (`scripts/verify-tackroom.sh`, a verify-tackroom skill and step-by-step feature checks), contributed by KyoMio.

## 0.2.0 — second preview

- Skills installed inside a project are checked for updates too, each project on its own in Updates.
- Agents can do more over the command line and a local MCP server: read a skill, check for updates, read History, and ask to apply an update to a global managed skill without local edits, pin a version or change a tag. Several requests can arrive as one card; tick the ones you want. Every request still waits for your approval.
- Ask an agent to explain a skill or an update: Tackroom copies a short request to paste into your agent, and the plain-words answer shows next to Tackroom's own risk check. Recognizable private keys are withheld from agents.
- Write a new skill in the app, export a skill list for a friend and open one to install with a preview, and optionally keep CLAUDE.md, AGENTS.md and GEMINI.md alike.
- Switch a whole tag per agent at once; see each agent's context size, a plain health check, and skills you haven't used.
- History grouped by day, week and month, with search and a per-skill view; keyboard shortcuts and ⌘K quick commands; drag a skill out as a .zip that leaves out common credential files; Settings can choose which folder Tackroom reads and writes for an agent.
- Livelier, quieter screens: explanations appear in a small bubble on hover, agents show their own app icons, Docs groups fold, and the by-name-only filter is now 僅限指定.
- macOS 27 window controls (the traffic lights) look and click as they should.
- Faster: scans of large skill collections run about three times faster, and counting frequently used skills no longer keeps the CPU busy.
- Many safety fixes from repeated reviews: updates, undo and resumed work check that nothing changed in between, and project actions check it is still the same project.
- New app icon: a lowercase “t” whose foot is the hook.
- First launch opens with a short welcome in the window (no pop-up): what was found and three ways in.
- 需注意 / Needs attention is grouped by urgency, each kind with one plain sentence; broken links, extra links and differing copies get a fix button (previewed, undoable).
- Undo straight from the confirmation toast.
- MCP overview also reads Cursor, OpenCode and Gemini CLI. MCP requests show the sender's self-reported name; lookups include the agent's working folder.
- The `tackroom` command line speaks 繁體中文, 简体中文 and English.
- Search also looks inside SKILL.md. Help › Export Diagnostics writes a summary without skill names or secrets.
- Clearer secondary text (WCAG AA), Increase Contrast honored, switches labelled for VoiceOver.
- Builds run on Apple silicon and Intel; scripts for Developer ID signing and notarization (docs/RELEASING.md).
- Fixes: renamed projects keep their records; undoing a project removal brings back exactly what was removed; two projects with their own versions are no longer reported as a conflict; leftover temporary downloads are cleaned up.

## 0.1.0 — first public preview

The first version shared outside the author's Mac.

- Overview of the skills loaded by Claude Code, Codex, Antigravity, DeepSeek Harness, Cursor, OpenCode and Gemini CLI (GitHub Copilot and Devin CLI read-only, shown when installed), with duplicates, differing copies and broken links pointed out.
- Manage a skill: one copy in a git-backed store, linked into each agent you turn it on for; switch it per agent.
- Install from GitHub, a folder or a `.zip`, globally or into a project, with a risk check first.
- Update review every 6 hours that keeps the author's changes apart from your own edits, with merge, keep-mine and take-new options and plain-language risk notes.
- Outside-change detection, History with undo for every change, and agent requests through the `tackroom` command line.
- Read-only MCP overview (secret values never shown), instruction file editing, tags, frequently used skills.
- Interface in 繁體中文, 简体中文 and English.
