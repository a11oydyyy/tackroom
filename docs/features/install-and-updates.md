# Install and updates

Install and updates let a user preview a local folder, `.zip`, or GitHub skill with risk analysis before installing, and inspect upstream updates separately from local edits.

## Sub-features

- `install-sheet` opens the install modal prefilled with a local folder or GitHub target and computes risk notes.
- `github-preview` accepts a repository, tree or SKILL.md link. It displays fetch status, errors, risk checks and a preview before enabling installation.
- `operation-progress` shows running operations, known counts or an indeterminate bar, and completion of quick saves.
- `bulk-install` separates selection, risk findings, plugin matches and the final plan. Paging and filtering leave other selections intact. The app recognizes the same source, ref and member path. It keeps an unrelated skill with a matching name by assigning a unique name to the incoming copy.
- `install-spotlight` highlights newly installed skills after confirmation.
- `app-updates` shows the installed app version, manual update check and daily check preference. Daily checks are on by default and can be turned off in Settings. Changing this preference leaves skill pack updates unchanged.
- `updates-offline` compares a fresh GitHub install with its cached upstream version.
- `updates-cli` checks upstream status for managed skills (`tackroom updates --json`).
- `updates-ui` opens the `更新` view showing pending upstream updates or the empty state.
- `updates-batch` reviews multiple pending global or project updates, applies the checked items, and offers one restore from `紀錄`.

## How to get to it (user POV)

- Press `⌘N` or drag a folder/`.zip` onto `TackroomApp` to open the install sheet.
- Choose `Tackroom → 檢查更新…` or use the same button in Settings to check the app itself.
- Paste a GitHub link and press Return or click Fetch. Review skills, risk notes and the plan, then click Install. Back lets you change the source. When blocked, read the message above the buttons.
- Rescan, preview a change or apply a reviewed plan to see progress. A short background operation can finish before the bar appears.
- Select `更新` in the sidebar or press `⌘⇧U` to check upstream updates.
- Click `全部更新…` in `待審` when at least two updates are pending.
- Run `tackroom updates --no-fetch` to compare against the cached upstream version.

## Driving it with scripts/verify-tackroom.sh

Preconditions:

- `./scripts/verify-tackroom.sh doctor` passes and `seed` has run.
- `$TACKROOM_VERIFY_DIR/fixtures/installable-skill/SKILL.md` exists.

- **Check the packaged app.** After building the bundle and seeding the verification home, run `./scripts/verify-tackroom.sh app-updates "$TACKROOM_VERIFY_DIR/artifacts/app-updates.png"`. The command checks that the build turns daily checks on by default, then switches the schedule off for this launch. Confirm the version, button and disabled daily schedule. Normal isolated launches skip Sparkle. Use a disposable app with a dedicated bundle ID, isolated home and local test feed for install tests. A changed feed must fail signature verification. A valid newer version must show release notes, install after confirmation, relaunch and report the new version. Check again for the up-to-date result.
- **Open install sheet for local fixture.** Launch `TackroomApp` with `-showInstall`. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/install-sheet.png" -- -showInstall "$TACKROOM_VERIFY_DIR/fixtures/installable-skill" -snapshotWindow sheet -welcomeSeen YES -appearance light`. Check the risk result and preview for `installable-skill`. In the isolated app, change the selected agents and switch projects rapidly. Confirm that only the latest selection can be installed and that clearing all agents disables installation.
- **Choose between same-name skills.** Open the sheet with `-showInstall "$TACKROOM_VERIFY_DIR/fixtures/duplicates" -snapshotWindow sheet -welcomeSeen YES`. Both copies start unchecked. Only `beta/demo` has a script warning. Selecting either copy deselects the other.
- **Review a large pack.** On a fresh seed run `./scripts/verify-tackroom.sh seed-bulk`. Adopt `alpha-skill` using `-proposeAdopt alpha-skill -autoConfirm 0.2`, then install the baseline pack using `-proposePack "$TACKROOM_VERIFY_DIR/fixtures/pack" -autoConfirm 0.2`. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/bulk.png" -- -welcomeSeen YES -showInstall "$TACKROOM_VERIFY_DIR/fixtures/bulk" -snapshotWindow sheet`. Expect 60 selected, 2 namespaced copies, 15 skills with high-risk findings and 42 plugin matches across Claude Code and Codex. Confirm the plugin list distinguishes Claude Code names from possible duplicate loading in Codex.
- **Check the installation.** In the isolated window, page to items 6–10, check the risk and plugin pages, then preview the changes. After confirming, verify 63 managed skills with `./scripts/verify-tackroom.sh inspect`. The original `alpha-skill` and `pack-one` must be intact. The new copies have the prefix `bulk-`. Reopen the same source and check that the original names resolve to the existing members without another install.
- **Check an incomplete link.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/invalid.png" -- -welcomeSeen YES -showInstall https://github.com/org/ -snapshotWindow sheet`. Confirm the address guidance above the buttons.
- **Check a GitHub folder online.** With network access, run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/github.png" -- -welcomeSeen YES -showInstall https://github.com/anthropics/skills/tree/main/skills/pdf -snapshotWindow sheet -snapshotDelay 12`. Check that only the selected skill appears. A slow connection may still show Fetching. Check `./scripts/verify-tackroom.sh inspect` for the unchanged store.
- **Check scan progress.** Run `./scripts/verify-tackroom.sh snapshot-scan "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/scan.png"`. The running scan shows a count while waiting for the fixture queue. Reopen with a normal snapshot and confirm the bar clears.
- **Check CLI updates.** Run `updates` in isolated mode. Run `./scripts/verify-tackroom.sh cli -- updates --json`. Exit code `0` and stdout outputs `[]` when no managed GitHub skills exist.
- **Render Updates view.** Open the updates tab in `TackroomApp`. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/updates.png" -- -selectUpdates 1 -appearance light`. `sips` reports valid PNG dimensions.
- **Capture the batch review.** Run `./scripts/verify-tackroom.sh seed-updates` in a freshly seeded verification home. The four local Git updates cover a direct update, a medium-risk update, a high-risk update, and an update with local edits. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/update-batch.png" -- -selectUpdates 1 -showUpdateBatch YES -snapshotDelay 18`. Verify the bottom-right overlay has two checked items, the medium-risk reason, and two rows under `需逐一審閱`, including `batch-edited` with `本機已修改`.
- **Capture the batch in Activity.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/update-batch-activity.png" -- -selectUpdates 1 -showUpdateBatch YES -autoConfirmUpdateBatch 1 -afterUpdateBatch activity -snapshotDelay 12`. In the stand-in home, the app waits one second after preparing the review and applies the default selection, then opens `紀錄`. Check for two updates under the batch header with `全部恢復`. In the isolated app, confirm restore and verify all four updates are pending again.
- **Confirm from another window.** In the isolated app with two windows, open a batch, uncheck one eligible row, and expand its preview. In the second window, verify the same checkbox and preview state, then press Return and check Activity for only the checked update.
- **Review a row individually.** Open a row from `需逐一審閱`. If a refresh removes the selected update, the detail shows `這個更新已不在待審清單。` until another row is selected. High-risk findings are red and medium-risk findings are amber.

- **Verify a real completion.** In the isolated app, set a search and list filter, then install the local fixture. Confirm the preview. Verify the new row is selected and centered, other skill rows fade, and a row click clears the spotlight immediately. Repeat via the create sheet, an approved install request, and a project install. Check that a project install opens its project and a batch highlights the visible installed rows.
- **Record the spotlight.** Run `./scripts/verify-tackroom.sh spotlight-frames "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/spotlight" -- -mockSpotlight alpha-skill,beta-skill -spotlightDelay 4 -spotlightSlow 1`. Inspect the PNG sequence and `times.txt` for the scroll, lift, ring, hold, and fade. With Reduce Motion enabled, the scroll jumps, the row keeps its size, and the hold is shorter.
- **Compare a fresh GitHub install offline.** Install a GitHub skill in a freshly seeded app, then run `./scripts/verify-tackroom.sh cli -- updates --no-fetch` before checking for updates. The skill has an upstream comparison without a missing-download error.

- **Keep working during installation.** Confirm an install, then navigate to another page, edit the search, change a filter, or select another row while the write or scan runs. Verify the list refreshes and the newer interaction is preserved.
- **Check matching names across scopes.** While viewing a project copy, install a global skill with the same name. Verify Tackroom opens the overview and highlights the global installation.

## Gotchas

- Batch confirmation rechecks each selected update before applying it. If the links to a global skill change during review, that skill stays pending. Updates that succeed stay available to restore together from the toast or Activity.
- `InstallSheet` uses an attached sheet. Pass `-snapshotWindow sheet` to capture the sheet itself.
- The recording command requires a displayed macOS window and a new output directory.
- GitHub installation and update checks need network access. Use `$TACKROOM_VERIFY_DIR/fixtures/installable-skill` for deterministic offline verification.
