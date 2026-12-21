# Changelog

## 0.2.9

- Delete a managed skill pack in one review and restore its members together.
- Review the projects that use a global skill before deleting it. Undo restores its project shortcuts, Git exclusions and copies. Skills installed separately in a project stay in place.
- See which agents keep a read-only copy, and reveal that copy in Finder.
- Follow deletion in the list and use the named undo action or ⌘Z while the result is visible. Text editing keeps priority.

## 0.2.8

- New app icon and version switcher. Use ticket stubs or an adding machine to see the shared version and copies used by individual agents. The lamp identifies issues that need attention.
- Create an independent version, compare copies and review a merge back into the shared skill. Manage project skills in place.
- Search and select skill text, follow headings, copy code and open other files in the same skill.
- Updated the skill library, installation and update review screens. Progress appears on the control you pressed. Dark mode and compact layouts are easier to read.
- Fixed interrupted writes, stale previews, repeated update clicks, document saves and navigation from History and the menu bar.
- Removed agent explanation requests and the MCP tools `list_explain_requests`, `get_explain_material` and `submit_explanation`. Other agent proposals remain available.

## 0.2.7

- Clicking around the app is smoother. Choosing a skill redraws only what changed, and the longest pause when switching pages is about half as long.
- Tackroom no longer hangs on quitting after a skill was dragged in the list.
- Skills in a pack's detail page light up under the pointer, and the whole row can be clicked.
- The update policy button in a pack returns to its normal look when its menu closes.
- Rows in every list use the same backgrounds: none at rest, light grey under the pointer, a deeper grey with a thin edge when selected.

## 0.2.6

- Skill packs, project scopes, plugin skills and agent-specific versions, contributed by KyoMio. Skills from one repository appear as a pack that can be switched, pinned and updated together.
- Register a project in the sidebar and turn skills on for that project only, through a link kept out of Git or as an independent copy you can commit.
- Keep a separate version of a skill for an agent that needs different instructions. An optional command line agent of your choice can help adapt or merge the text.
- See which plugin provides a skill, and make an independent copy to customize it.
- Differences in file permissions can be reviewed, and broken links can be reconnected to a skill folder. Switching a skill on or off refreshes only what changed.
- The skill page shows agents as one row of icons again, with each explanation in the note under the pointer. Descriptions show two lines and open with a click. Notices and tag capsules are aligned.
- In the list, a pack and its members share one quiet panel and open and close with a short animation. A closed pack shows how many of its skills need attention and which agents use them.
- Gemini CLI is shown with the Gemini mark.

## 0.2.5

- Run Tackroom on macOS 13 Ventura or later. The universal download supports Apple silicon and Intel. A smaller Intel download is also available.
- Compare skill copies in a narrow window without clipping the controls. An agent that reads multiple copies now appears beside the one it actually loads.

## 0.2.4

- Check for Tackroom updates from the app menu or Settings. Review the release notes, install the signed download and relaunch. Daily checks can be turned off in Settings.
- The separate Check for Skill Updates command keeps its ⇧⌘U shortcut.
- Upgrading from 0.2.3 or earlier requires one manual download.

## 0.2.3

- Skill list icons no longer overlap. On crowded rows, open the +N menu to jump to another agent with the same skill selected. The menu adapts as you resize the list.
- Review pending updates together, choose which to apply, and restore the batch from History. Local edits and higher-risk changes stay separate for individual review.
- Compare copies side by side with matching lines aligned. Update previews show more of the surrounding text and use shorter revision IDs.
- The install sheet waits for risk checks and keeps the preview in sync with the selected project, agents and skills. If multiple sources offer the same skill name, choose which copy to install.
- Merging updates preserves ordinary files and existing output folders. Conflicting file and folder paths stop the merge before writing. Agent explanations omit symbolic link targets.
- Faster folder scans and comparisons, with fewer repeated file checks and less memory used for large line-by-line comparisons.

## 0.2.2

- Every agent is shown with its own icon. When the agent's app is not installed, Tackroom uses the official mark that ships with it instead of a two-letter square.
- 21 more agents are recognised, read only and listed only when installed: OpenClaw, Hermes Agent, Cline, Kiro, Factory Droid, Amp, Roo Code, Kilo Code, Qwen Code, Trae, Goose, Augment, Junie, Continue, Crush, Zed, Warp, Kimi Code, OpenHands, Qoder and Mistral Vibe. Their skill folders follow each agent's documentation.
- Skill page redesigned as a receipt: source, dates, copies, health, context size and location on one card, with a seal for the source site, optional notes beside it, and quiet signs of age for skills left unchanged for a long time.
- Every unmanaged skill states where it came from (skills.sh record, Claude Code plugin, shipped with the agent, git checkout, link or unknown), and 標記來源 records a source for one that has none. Clicking 未管理 brings a skill under management. Claude Code plugin skills are listed as `plugin:skill`.
- Agent icons in the list spread out when the pointer rests on a row; clicking one opens that agent's page with the same skill selected. In the skill page, agents that do not fit fold into “+N”.
- Delete skills from the toolbar, menus, multi-select or ⌫. Managed and unmanaged copies go to the Trash with one preview and can be restored together.
- Auto-tag untagged skills from a button beside sort. Sidebar sections can be collapsed, and the filter in the floating bar can be dragged.
- Calmer motion throughout: one set of restrained timings, plain fades with Reduce Motion, and faster switching between skills (no full rescan each time a skill is shown).
- Columns keep to the width they are given, so multi-selection no longer pushes the window content sideways. The sidebar button works again on macOS 27.
- Deleting refuses to move a folder that another agent reaches through a link or that holds another skill, and checks again before writing that each folder is still what the preview showed. `tackroom show` reads Claude Code plugin skills by their listed `plugin:skill` name, and turning a plugin off in Claude Code updates the list.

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
