# Install and updates

Install and updates let a user preview a local folder, `.zip`, or GitHub skill with risk analysis before installing, and inspect upstream updates separately from local edits.

## Sub-features

- `install-sheet` opens the install modal prefilled with a local folder or GitHub target and computes risk notes.
- `install-spotlight` highlights newly installed skills after confirmation.
- `updates-offline` compares a fresh GitHub install with its cached upstream version.
- `updates-cli` checks upstream status for managed skills (`tackroom updates --json`).
- `updates-ui` opens the `更新` view showing pending upstream updates or the empty state.

## How to get to it (user POV)

- Press `⌘N` or drag a folder/`.zip` onto `TackroomApp` to open the install sheet.
- Select `更新` in the sidebar or press `⌘⇧U` to check upstream updates.
- Run `tackroom updates --no-fetch` to compare against the cached upstream version.

## Driving it with scripts/verify-tackroom.sh

Preconditions:

- `./scripts/verify-tackroom.sh doctor` passes and `seed` has run.
- `$TACKROOM_VERIFY_DIR/fixtures/installable-skill/SKILL.md` exists.

- **Open install sheet for local fixture.** Launch `TackroomApp` with `-showInstall`. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/install-sheet.png" -- -showInstall "$TACKROOM_VERIFY_DIR/fixtures/installable-skill" -appearance light`. PNG captures the window with `installable-skill` loaded in the install sheet.
- **Check CLI updates.** Run `updates` in isolated mode. Run `./scripts/verify-tackroom.sh cli -- updates --json`. Exit code `0` and stdout outputs `[]` when no managed GitHub skills exist.
- **Render Updates view.** Open the updates tab in `TackroomApp`. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/updates.png" -- -selectUpdates 1 -appearance light`. `sips` reports valid PNG dimensions.

- **Verify a real completion.** In the isolated app, set a search and list filter, then install the local fixture. Confirm the preview. Verify the new row is selected and centered, other skill rows fade, and a row click clears the spotlight immediately. Repeat via the create sheet, an approved install request, and a project install. Check that a project install opens its project and a batch highlights the visible installed rows.
- **Record the spotlight.** Run `./scripts/verify-tackroom.sh spotlight-frames "$TACKROOM_VERIFY_DIR/artifacts/install-and-updates/spotlight" -- -mockSpotlight alpha-skill,beta-skill -spotlightDelay 4 -spotlightSlow 1`. Inspect the PNG sequence and `times.txt` for the scroll, lift, ring, hold, and fade. With Reduce Motion enabled, the scroll jumps, the row keeps its size, and the hold is shorter.
- **Compare a fresh GitHub install offline.** Install a GitHub skill in a freshly seeded app, then run `./scripts/verify-tackroom.sh cli -- updates --no-fetch` before checking for updates. The skill has an upstream comparison without a missing-download error.

- **Keep working during installation.** Confirm an install, then navigate to another page, edit the search, change a filter, or select another row while the write or scan runs. Verify the list refreshes and the newer interaction is preserved.
- **Check matching names across scopes.** While viewing a project copy, install a global skill with the same name. Verify Tackroom opens the overview and highlights the global installation.

## Gotchas

- `InstallSheet` is presented as a SwiftUI `.sheet`; `-snapshot` captures the main window view hierarchy, so confirm sheet presentation cleanly when testing modals.
- The recording command requires a displayed macOS window and a new output directory.
- GitHub install and fetching new upstream versions require network access; use `$TACKROOM_VERIFY_DIR/fixtures/installable-skill` for deterministic offline verification.
