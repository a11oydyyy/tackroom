# Skill overview

Skill overview lets a user inspect every skill loaded across agents, spot differing copies or broken links, and view project-scoped skills alongside global ones.

## Sub-features

- `overview-cli` lists every agent's loaded and broken skills as JSON or text.
- `overview-status` reports where a single skill lives, who uses it, and whether Tackroom manages it.
- `overview-compare` shows differing copies side by side, including flat Markdown skills, and refreshes them after a scan.
- `duplicate-loads` compares one agent’s loaded paths and their files, including identical copies, linked folders and plugin entries. Shortcut cleanup has a separate preview.
- `overview-project` includes project-local skills when passed a project path.
- `overview-sort` changes the skill list order while keeping pinned skills first in their sections.
- `overview-gui` renders the main Tackroom three-column window with counts and issue badges.
- `overview-auto-tag` previews tag suggestions for untagged skills, applies the checked suggestions, and can undo the batch from its toast.
- `overview-sidebar` collapses sidebar sections while keeping the active row visible and remembers the state on relaunch.
- `overview-dock-drag` previews the filter under the pointer and commits it on release.
- `overview-details` adds small touches: counts turn one notch like an odometer, skills installed from a web address carry a seal pressed into the paper (site and day round the rim in the data face, grooves blind or lined with bronze or graphite foil, by lot from the skill's name) where the receipt's double rule stops, resting on a row lights its siblings from the same repository or plugin, notes are written in the receipt's margin (`~/.tackroom/notes.json`, searchable), and a receipt ages with the skill without changing colour: a paper grain, a fold after a month, a second after half a year, and printed values that fade unevenly; a skill that changes gets a fresh receipt.
- `overview-provenance` says where an unmanaged skill came from on its line of particulars and the receipt's 來源 row (skills.sh's install record, a Claude Code plugin, shipped with the agent, a git checkout, a link elsewhere, or 來源不明), lists the skills of Claude Code plugins that are on as `plugin:skill` (shown, not managed), and lets the user mark a source for a skill without a record (`~/.tackroom/origins.json`).
- `overview-row-agents` shows separate agent icons and groups extra agents in a `+N` menu. Both shortcuts open the agent page and keep the same skill in view.

## How to get to it (user POV)

- Choose a skill marked 重複載入. Click 並排比較 on that notice or choose 比較重複載入的副本 from the top-right menu. With more than two entries, pick the paths above the comparison. Use 移除多餘的捷徑… when available to preview cleanup.

- Open TackroomApp to the default `Skill 總覽` sidebar item.
- Select a skill. Its description shows two lines; when there is more, click it to open the rest and again to fold it. Management, comparison and reminder controls sit below its description. Choose `忽略` to dismiss a warning and `恢復提醒` on the receipt to restore it. Each agent icon explains its state in its hint, including access through another folder. The receipt shows the source, version, dates and skill text.
- For differing copies, choose `比較並納管…` on an unmanaged skill or `並排比較` on a managed one. Choose either version to preview the folders, shortcuts and shared readers affected. For a managed skill, the selected files become the managed version. The skill keeps its pack and subscription. A linked installation moves into the store, and the active agent entries become shortcuts. External repositories and other versions outside the comparison stay in place. Use Activity to restore the previous folders and shortcuts. If a shortcut's external target has moved or changed, restore that target first.
- Open the sort menu to the right of the search field on a skill page.
- Run `tackroom list [--project <folder>] [--json]` or `tackroom status <skill> [--json]` in a terminal.
- Start automatic tagging with the button on `未分類`, the `標籤` header's context menu, or `前往 → 自動分類…` (⇧⌘T).
- Click a sidebar section header to toggle it. Hold ⌥ to apply that header's new state to all four sections.
- Click a filter in the bottom capsule or press any filter and drag horizontally. Press Esc while dragging to restore the original preview.
- Write a note from a row's context menu, the detail pane's `⋯ → 寫備註`, or the faint pencil under the receipt's particulars; click a written note to change it, empty it to rub it out.
- On an unmanaged skill without an install record, click `標記來源` on the line of particulars (or click a marked, git or link source) and save a link or a sentence; clear it from the same box.
- A skill row has no ground of its own at rest, a light grey one under the pointer, and a deeper grey one with a thin edge when selected. This holds in the plain list, in a pack and in a suggested group. Skills from one repository or plugin show as one group on a shared panel.
- In the overview, rest the pointer over the icons at the lower right of a row. Click a highlighted icon or choose an agent from `+N`.

## Driving it with scripts/verify-tackroom.sh

Preconditions:

- `./scripts/verify-tackroom.sh doctor` passes and `seed` has run.
- Real agent folders on the host may still appear if not inside `TACKROOM_HOME`, while seeded skills live inside `$TACKROOM_VERIFY_DIR/home`.

- **Choose the version of a managed skill.** In a fresh seeded home run `./scripts/verify-tackroom.sh seed-managed-comparison`. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/choose.png" -- -selectSkill compare-linked -openCompare YES -proposeVersion right -welcomeSeen YES`. The preview lists both entrances. Compare `inspect` before and after the preview. Add `-autoConfirm 0.2` in the stand-in home to apply it. Check that the shared and DeepSeek shortcuts resolve to the stored copy with “Three routes.” and the original repository remains unchanged. Repeat in a fresh home with `left` for “Two routes.”. The two agents should no longer show a version conflict.

- **Compare duplicate loads.** After a fresh seed run `./scripts/verify-tackroom.sh seed-duplicates` once. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/double-copy.png" -- -welcomeSeen YES -selectSkill double-copy -compareDuplicates codex`. Check two different paths, matching contents and no removal action. Repeat with double-link for one target, double-diff for changed lines, review and tools@market:review for plugin ownership, and triple-copy for the two selectors. On double-link, open the removal preview, cancel it, and confirm both links remain. Use `./scripts/verify-tackroom.sh cli -- status double-copy --json` to check both Codex entries are loaded as duplicates.

- **List skills as JSON.** Query all agents. Run `./scripts/verify-tackroom.sh cli -- list --json`. Exit code `0` and stdout list `alpha-skill` (`loaded`), `beta-skill` (`loaded`), `shared-diff`, and `broken-link` (`not-loadable`).
- **Compare two copies.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/compare.png" -- -selectSkill shared-diff -openCompare YES -welcomeSeen YES`. Confirm the two descriptions and body lines are paired under the correct agent names. Cursor belongs only on the Claude Code side because it skips the Codex copy. Repeat with `-mockListWidth 560` and check that both version buttons fit below their respective columns. Each opens a preview for the corresponding path. In the isolated app, change one fixture while the comparison stays open. After a scan, check that the edited side refreshes.
- **Inspect one skill.** Query `shared-diff`. Run `./scripts/verify-tackroom.sh cli -- status shared-diff --json`. Exit code `0` and JSON show `"managed": false` with both `claude-code` and `codex` copies.
- **Inspect project scope.** Include the seeded project. Run `./scripts/verify-tackroom.sh cli -- list --project "$TACKROOM_VERIFY_DIR/sample-project" --json`. Exit code `0` and `claude-code` includes `proj-skill` with `"scope": "project"`.
- **Render GUI overview.** Capture the default window with `alpha-skill` selected. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/overview.png" -- -selectSkill alpha-skill -appearance light`. `sips` reports valid pixel dimensions and the PNG is saved in artifacts.

- **Capture the sort menu.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/sort.png" -- -mockSortMenu YES -skillSort installed -welcomeSeen YES`. Verify the tinted button, five sort choices, both date directions, and row dates. With no pins, the main skill list has no section heading.
- **Check manual-only sorting.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/manual-sort.png" -- -showManual YES -skillSort name -welcomeSeen YES`. Verify the seeded `beta-skill` appears without a group heading.
- **Check order and persistence.** In the isolated app, pin two rows, change the sort and direction, and relaunch without `-skillSort`. Check retained settings and pin order. On a registered project page, check the order within each section. In `需留意`, check that urgency headings remain and the sort control is dimmed and explains the fixed order on hover. Capture with `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/attention-sort.png" -- -showAttention YES -skillSort name -mockSortMenu YES -showHint list.sort -welcomeSeen YES`.

- **Check usage availability.** With usage counting on, check that a known zero shows as unused and unknown counts have an empty usage slot and sort last in both directions. Turn counting off in Settings and verify that Usage Count is disabled and the list displays Default Order. Turn it back on to restore the saved choice.

- **Preview and apply tags.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/auto-tag.png" -- -showAutoTag YES`. Check the grouped suggestions, tag counts, and checked rows. In the isolated app, clear one group's checkbox, apply the checked rows, and use the toast's Undo. Read `"$TACKROOM_VERIFY_DIR/home/.tackroom/tags.json"` to confirm each resulting assignment.
- **Check collapsed sections.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/collapsed.png" -- -selectDocs YES -sidebarCollapsed browse,projects,agents,tags`. Check the section counts and that the selected Docs row stays visible. In the isolated app, ⌥-click a header to expand all sections, collapse Projects, then relaunch without the flag to check persistence.
- **Check the drag and release.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/dock-drag.png" -- -welcomeSeen YES -dockDragDemo YES`. The resulting filter should be `僅限指定`. For a frame sequence, create a directory and pass `-dockFrames <dir>` together with `-dockDragDemo YES`. In the isolated app, drag through the filters and release outside the capsule, then repeat and press Esc before releasing. Confirm the list updates only after a completed drag.
- **Check the agent overflow menu.** After seeding, run `./scripts/verify-tackroom.sh seed-row-agents` and `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/row-many.png" -- -selectSkill many-agents -welcomeSeen YES`. The row shows three separate icons and `+4`. Repeat with `-mockListWidth 300 -mockAgentHover many-agents:codex` and a different output path. Expect two icons, Codex highlighted, and `+5`. In the isolated app, open `+5` and select Gemini CLI. Check that the agent page opens on `many-agents`. The row's accessibility actions should include every active agent.
- **Check the row's agent icons.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-overview/row-agents.png" -- -welcomeSeen YES -mockAgentHover shared-diff:claude-code`. The `shared-diff` row shows separate icons with Claude Code lit. Other agents may also load the same folders. Off-screen snapshots ignore greyscale, so the other icons only look faded; check grey in the isolated app. There, sweep the pointer quickly down the list and confirm no row moves. Rest on a row, then on one icon, and click it. The window shows that agent's page with the same skill selected and centred in the list, the search field empty, and the filter on 全部. Repeat from 需留意, from 未管理, and from a search, and once with the skill under 「Plugin 與內建」. ⌘-click and ⇧-click on spread icons pick rows instead of opening the page.

- **Time clicking about.** In the isolated app (launched with `open -g`), use `-motionTour mouse -tourMeter YES -tourClicks "skill:420,402;page:100,450"` to click those points (from the window's top left) in the parked window. It prints the slowest frame and the main thread's work for each kind of click; `-tourPace` sets the seconds between clicks and `-tourTrace YES` lists each click's late frames. Compare two release builds on the same Mac, in turns: single runs vary.
- **Check the small touches.** In the isolated app (launched with `open -g`), use `-motionTour dismiss,dismiss -tourFrames <dir> -tourScale 2 -tourCrop 290,600,340,72` to record the 需留意 count turning down and up; `-mockRowHover <skill>` to see a row as under the pointer; `-motionTour note -tourNote <text>` to watch a note being written; `-mockDescriptionOpen YES` to see a long description opened; `-mockTagHover YES` to see the tags in the detail pane as under the pointer; `-mockStripHover <agent id>` to see an icon in the detail pane's agent row under the pointer; `-sealFinish blind|bronze|oxblood|graphite` to compare seal finishes; `-receiptAge 0`, `-receiptAge 60` and `-receiptAge 400` to compare a new, a two-month and a year-old receipt. A skill whose lockfile source is `github:` or an `http(s)` git remote shows the seal; `file://` and local sources do not.

## Gotchas

- `TackroomApp` snapshot delay is clamped to at least 6 seconds (`TackroomApp.swift:72`), so each `snapshot` call takes ~6-8 seconds.
- A click on the row's icons selects the row until they have spread; click only after resting on the row.
- Running `tackroom` directly without `scripts/verify-tackroom.sh cli` hits the real `$HOME` unless `TACKROOM_HOME` is explicitly exported.
