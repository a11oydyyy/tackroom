# Tackroom verification map

This directory is the maintained source for verifying the user-facing behavior of Tackroom. Read the index before driving the app, then use the matching feature file as the recipe.

For the detail toolbar and version status, use `seed` with `-snapshotHeadless YES -selectSkill shared-diff -snapshotCompact YES -versionSwitcher stubs`. Check that a wrapped line starts with its text, and that the comparison action appears only once. Repeat with `-versionSwitcher machine -appearance dark`. Use `seed-reading` and `-selectSkill meeting-notes -mockReading find:決議` to check that the document scrolls below the toolbar. With a fresh seed, check `-selectDocs 1` and the disabled primary button in `-snapshotWindow install -showInstall "$TACKROOM_VERIFY_DIR/fixtures/installable-skill" -appearance dark`.

For write admission, recovery and draft preservation, run `swift test --filter WriteAdmissionTests` in the isolated project. With a populated Activity page, “查看 skill” should select the requested skill. From another page, the menu bar’s external-change action should open Overview with the attention filter.

After `seed`, run `scripts/verify-tackroom.sh profile-ui` to measure selection, sidebar toggles, search, filtering and a 60-to-240-line Markdown expansion and collapse. The hidden window uses its own 140-skill library. Each `PERF` line reports synchronous main-thread time in milliseconds over 12 samples after two warm-ups. Compare repeated runs on the same machine with the same build configuration. These timings exclude deferred loading and display compositing. Check that `artifacts/heading.png` starts at Section 192.

Use `scripts/verify-tackroom.sh profile-ui --motion` for continuous input. It scrolls the list and article both ways, selects skills rapidly, resizes the columns, reverses the sidebar animation and reflows a short document. Check `artifacts/motion.png` for the final selection and matching detail (`library-002`). After six warm-ups, each sequence records 60 samples (20 sidebar reversals, 30 short document resizes). The p95 is the 95th percentile of synchronous work. Delay-p95 measures extra wait beyond the requested 8 ms between inputs. Neither measures screen refresh rate.

For [update receipts, grouped checks and floating actions](./install-and-updates.md), use the local Git fixture from `seed-updates` and select `batch-individual`. Check both standard and compact widths.

For [pack name conflicts](./skill-packs.md), use `seed-updates --conflict` in a fresh fixture and capture `-snapshotHeadless YES -selectUpdates YES -snapshotWindow packConflicts`. Add `-packChoice compare`, `keep` or `separate` to inspect each outcome before confirmation.

For [the Updates badge after a confirmed sync](./skill-packs.md), use `seed-updates --pack-sync` in a fresh fixture, then `-snapshotHeadless YES -selectUpdates YES -snapshotWindow packSynced -autoConfirm 0.2`. This writes only to the isolated test store.

For [where a change shows](../operation-progress.md#where-a-change-shows), capture `-snapshotHeadless YES -selectSkill alpha-skill -welcomeSeen YES -mockWork 正在準備刪除預覽… -mockWorkAt preview:toolbar:trash`. The trash button turns into the working ring and nothing shows at the bottom. Without `-mockWorkAt`, the Skill overview icon turns. Use `-mockWork 正在檢查更新… -mockWorkAt update-check` on Overview to see the Updates icon turn. With `seed-updates`, capture `-snapshotHeadless YES -selectUpdates YES -selectUpdate batch-direct -mockFailure 無法連線至來源` to see a persistent row failure. Check that the risk line remains and the retry offers a new preview. For a real confirmation, use `seed-updates` then `-snapshotHeadless YES -selectUpdates YES -selectUpdate batch-direct -snapshotWindow reviewedUpdate -autoConfirm 0.5`. Only the isolated local upstream is accepted. To verify retry, increase the delay to 9 seconds, add `-verifyRetry YES` and change the exported batch-direct SKILL.md in the isolated source cache after preview. The capture requires a new unblocked preview without a second confirmation. Check that the store still has only the seed commit. A confirmed card that is still writing: `-proposeDelete alpha-skill -mockParting YES` (the confirm button turns on the card). A reason beside a control: `-mockReason 等目前的變更完成 -mockReasonAt preview:manage`. A change's result on the thing it changed: `-mockResult 已管理 -mockResultOn skill:alpha-skill -mockUndoName 復原管理` (the detail line; it must be as tall as without the flags, with 「＋ 新增標籤」 gone if it no longer fits), `-mockResult 已更新 -mockResultOn update:batch-caution` with `seed-updates` and `-selectUpdates YES -snapshotDelay 14` (the row stays where it was, checked, with 復原), or `-mockResultOn page:skills|updates|proposals|activity|mcp|docs` (the page's subtitle). Nothing shows at the bottom.

To check the handoff in motion, run `seed` and `seed-list`, then open the app with the isolated home, `-selectSkill alpha-skill -welcomeSeen YES` and no mocks. Confirm adoption and then deletion. Record each click through the following four seconds. The check must fade with the card before the result appears on the skill's line (adoption) or the page's subtitle (deletion). The result and its 復原 must stay readable through the follow-up scan. In Instruments, compare the app's non-system Animation Hitches from mouse down through 200 ms after release, then through 1.8 s for the card and 3.5 s for the refresh. A static screen can have long gaps between recorded frames.

For Tackroom artwork, capture `-snapshotHeadless YES -welcomeSeen YES -appearance light` and repeat with `dark`. Check the full-color inbox next to Tackroom in the sidebar footer and verify agent icons still load. Use `-snapshotHeadless YES -snapshotWindow menuBarIcon -appearance light` and repeat with `dark` to render the template and drop highlight without changing menu bar settings.

## Baseline preconditions

- Run `./scripts/check.sh` so `.build/debug/tackroom` and `.build/debug/TackroomApp` are built from current source.
- Set `export TACKROOM_VERIFY_DIR=/tmp/tackroom-verify-$RUN_ID` so concurrent or repeated runs do not touch real `$HOME` or each other.
- Run `./scripts/verify-tackroom.sh seed` to populate `alpha-skill`, `beta-skill`, `shared-diff`, `broken-link`, `.claude.json`, `.claude/CLAUDE.md`, `fixtures/installable-skill`, and `sample-project`.
- Run `./scripts/verify-tackroom.sh doctor` and require `cli_bin: ok`, `app_bin: ok`, and `seeded_home: yes`.
- For [skill text, selection and search](./skill-overview.md), run `seed-reading` after `seed` and capture `-selectSkill meeting-notes -mockReading find:決議`. Check the three matches and repeat with `-snapshotCompact YES` to verify the heading stays clear of the search field.
- For [note previews and search excerpts](./skill-overview.md), run `./scripts/verify-tackroom.sh seed-notes` once after seeding.
- To check [keyboard navigation and overlays](./skill-overview.md), run `seed-list`, then capture `-snapshotHeadless YES -paletteQuery customer`. Add `-snapshotCompact YES` for the minimum window. The offscreen skill picker only opens a matching skill.
- For the [large skill list](./skill-overview.md), add `./scripts/verify-tackroom.sh seed-list` once. It adds 120 numbered skills and three similar names to the isolated home.
- For [rapid sidebar clicks](./skill-overview.md), run `swift test --filter SidebarToggleTests`. This uses a hidden window with a native title bar. A borderless snapshot alone cannot verify the click target.
- For [ticket stubs and the adding machine](./version-sheets.md), use the same fork fixture with `-showSheet variant:claude-code`. Preview changes with `-proposeDistribution revert -snapshotWindow versionPlan`.
- For [multi-file receipts](./version-sheets.md#multi-file-receipts), start with `seed --version-files` and check both switchers at compact width.
- For [shared and independent versions](./skill-distribution.md), adopt the seeded alpha-skill, then use `-proposeDistribution fork@claude-code`. Check `status alpha-skill --json` after each step.
- For [agent access and version previews](./skill-overview.md), run `./scripts/verify-tackroom.sh seed-duplicates` after a fresh seed. Use `-snapshotHeadless YES -snapshotWindow versionPlan` to render the version confirmation content in isolation. This mode rejects automatic confirmation.
- For local UI iterations on Apple silicon, set `TACKROOM_ARCHS=arm64` for the trial build. Leave it unset for universal release builds and Intel compatibility checks.
- Check [first launch](./skill-overview.md) with `-snapshotHeadless YES -welcomeSeen NO`. For the [new skill form](./install-and-updates.md), use `-snapshotHeadless YES -snapshotWindow create` in an isolated home. The form renders without writing a skill.
- Check the [install form and button states](./install-and-updates.md) offscreen. Omit `-showInstall` for the empty install form. Use `-previewFeedback hover` or `-previewFeedback pressed` on the create form. For History, run `seed-updates` in a fresh fixture, then use `-snapshotHeadless YES -selectActivity YES -activitySearch no-match` to check the Show All action.
- For a background [install review](./install-and-updates.md), pass `-snapshotHeadless YES -snapshotWindow install -showInstall "$TACKROOM_VERIFY_DIR/fixtures/installable-skill"`. The isolated renderer accepts a local source and rejects automatic confirmation. Run `seed-bulk` for a 60-skill review.
- Never drive the real user `$HOME/.tackroom` store during verification.

## Driving conventions

- Start every recipe from the baseline seeded state unless its preconditions say otherwise.
- Run CLI commands through `./scripts/verify-tackroom.sh cli -- <command>`.
- Run GUI checks through `./scripts/verify-tackroom.sh snapshot <output.png> -- <flags>`. For background checks of the main content, pass `-snapshotHeadless YES`. This skips the desktop window even with a display connected. It cannot verify native sheet presentation, Settings, focus or pointer interaction.
- Verify file-system side effects with `./scripts/verify-tackroom.sh inspect`.
- Do not remove proof artifacts in `$TACKROOM_VERIFY_DIR/artifacts` during cleanup.

## Proof and skip reporting

- Capture the user action and the resulting state, not only the final screen.
- GUI proof includes a rendered PNG with non-zero dimensions from `sips`.
- CLI proof includes the command, stdout, stderr, and exit code.
- Mutation proof includes a read-only second view (`inspect` or `cli` JSON output) showing symlinks, lockfile entries, and store git history.
- Record the feature ID and entry point used with every artifact.
- Report an unreachable path with the attempted command and the unmet precondition.
- Do not report a skipped entry point as verified through a different path.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing the user-visible behavior. It then uses exactly four H2 sections in this order.

1. `Sub-features` lists short IDs with one line for each behavior.
2. `How to get to it (user POV)` lists every user entry point.
3. `Driving it with scripts/verify-tackroom.sh` starts with `Preconditions:` and uses labeled bullets that pair each user action with an exact command and observable result.
4. `Gotchas` lists traps that can waste or invalidate a verification run.

Keep implementation details out of the map. Name only user paths, stable handles, required state, commands, and observable proof.

## Features

- [Skill overview](./skill-overview.md) covers project skill management in place, independent global copies, inventory scanning, filtered counts and plugin-only search, agent shortcuts and overflow menus, comparisons of active versions and duplicate load paths, choosing either version of a managed skill, shortcut cleanup, broken links and unavailable health checks, project scopes, list sorting with known usage counts, fixed urgency order in 需留意, automatic tagging, sidebar sections, and drag-to-filter.
- [Projects, packs and plugin skills](./skill-packs.md) covers the global shared folder, agent visibility, project scope, searchable pack members, pack updates, plugin ownership, variants, and the model and reasoning controls for CLI assistance.
- [Adopt and toggle](./adopt-and-toggle.md) covers managing a skill, choosing file permissions, reconnecting broken shortcuts, confirming per-agent switches and undoing changes in Activity. See `seed-actions` for the isolated fixtures.
- [Delete skills](./delete-skills.md) covers deleting a whole managed pack, removing global skills together with project entrances, identifying surviving read-only copies, and restoring via ⌘Z or History. Use `-proposeDelete pack:pack-one` after installing the pack fixture. Use `-verifyReducedMotion YES` with a stand-in home to check fades without changing macOS settings.
- [Agent proposals](./agent-proposals.md) covers CLI proposal submission, status polling, and app review UI.
- [Install and updates](./install-and-updates.md) covers signed app updates with daily checks on by default, install destinations, high-risk selection, grouped shortcut previews, bulk search and paging, same-source reuse, namespaced copies, selection-specific previews, the new-skill spotlight, offline update inspection, and batch review, shared selection, and restore.
- [MCP and docs](./mcp-and-docs.md) covers user-scope MCP switches, batch adding, Keychain previews, undo, and interrupted operations for Claude Code and Codex, plus agent instruction docs.
