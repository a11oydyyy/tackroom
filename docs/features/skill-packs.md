# Projects, packs and plugin skills

Settings controls which agents appear. A pack groups skills from one repository or a user selection. Members can use global or project entrances and agent-specific variants. Plugin skills remain under their original owner.

## Sub-features

- `agent-visibility` remembers automatic, shown and hidden agents.
- `shared-folder` lists global `~/.agents/skills` entries once across all readers. Its own switch controls the shared entry for a skill or pack.
- `scope-switch` moves a managed entrance between global and project scope, including its Git exclusion.
- `pack-group` keeps a pack and its members in one quiet panel in the list. Closed, the header shows how many members need a look (names and reasons in the hint), the first three agents that use them and the member count.
- `pack-install` creates a collapsed pack with a searchable alias and per-agent switches.
- `pack-detail` opens a right-hand inspector with scope, agent counts, a searchable, paged member list and pack options.
- `pack-sync` previews updates, additions and retirements. Automatic updates require explicit authorization for that pack.
- `plugin-copy` displays plugin provenance and derives a separate copy.
- `variant` gives a selected agent its own editable copy.
- `skill-assistant` selects an installed CLI, model and reasoning effort per tool, with one-off choices for conflict resolution and adaptations.

## How to get to it (user POV)

- Open **Shared folder** in the sidebar to find skills in `~/.agents/skills`. Select a skill or a pack. Use **Manage existing copies…** to attach matching originals left over from an earlier installation. Review the paths and readers, then confirm. Use the shared folder icon to remove or restore those shortcuts for all readers. The agent switches control their own folders.
- Open Settings and choose a display mode alongside an agent. Use the sidebar to add a project or the project context menu to relocate it.
- In a project, select a managed skill and choose an agent. Use the Git exclusion option in the `…` menu to switch between a personal link and a shareable copy. Enabling globally clears that agent’s managed project entrances.
- Install a folder or repository. Choose takeover to reconcile existing copies. For a local pack, select several skills and use their context menu. Click the pack name to open its settings in the right column. Click the chevron to expand or collapse the list. The ellipsis menu still offers the same actions.
- In the list, click a pack to show it; click the arrow, or the pack already shown, to open or close it. Its `…` menu appears under the pointer and on right-click.
- In a pack, use the pencil to edit the alias and the agent controls to preview a change to the entire pack in the current scope. A partially enabled agent is half-lit; right-click it for both bulk actions. Select a member to open its individual settings. Local packs can bind to a repository. Remote packs have an update policy and a check button. A plugin pack allows a display alias and member navigation. Select a member to create an editable independent copy. Claude Code plugin originals keep their plugin-qualified names. Personal skills can be brought under management from the inspector.
- Check the Updates page to review membership and file changes. An upstream removal disables the member. Choose to keep it locally before the 14-day cleanup.
- Expand Plugin and built-in items to inspect a plugin and create an independent copy. In a managed skill’s detail pane choose an agent under `適配版` in the `…` menu to create, compare or reset a variant. Select the CLI, model and reasoning effort in Settings or the adaptation sheet. On an update with a SKILL.md conflict, choose a tool for this merge only and review its output. The model menu offers CLI defaults, known choices and a custom ID. The refresh button requests an updated list from Codex or Antigravity. Claude Code lists aliases.
- Missing command-line tools stay disabled in the menu. Install a CLI and rescan or bring Tackroom back to the foreground. A missing saved tool never triggers a different CLI. Automatic adaptations retain their own approved choices.

## Driving it with scripts/verify-tackroom.sh

Preconditions: Run the baseline seed and doctor checks. Save screenshots to `$TACKROOM_VERIFY_DIR/artifacts/skill-packs`. The following checks share the same isolated home.

- **Inspect plugin ownership.** Run `./scripts/verify-tackroom.sh cli -- list --json` and locate `tools@market:review`. Capture `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/plugin.png" -- -welcomeSeen YES -selectSkill tools@market:review -selectDelay 1.5`. Confirm the plugin and version in the detail pane.
- **Adopt.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/adopt.png" -- -welcomeSeen YES -proposeAdopt alpha-skill -autoConfirm 0.2 -selectSkill alpha-skill`. Run `./scripts/verify-tackroom.sh inspect` to verify the global link.
- **Switch scope.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/project.png" -- -welcomeSeen YES -selectProject sample-project -selectSkill alpha-skill -proposeProject alpha-skill@claude-code -autoConfirm 0.2`. Confirm the new link with `git -C "$TACKROOM_VERIFY_DIR/sample-project" check-ignore -v .claude/skills/alpha-skill`. The old global link is gone.
- **Create a variant.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/variant.png" -- -welcomeSeen YES -selectProject sample-project -selectSkill alpha-skill -proposeVariant alpha-skill@claude-code -autoConfirm 0.2`. Run `./scripts/verify-tackroom.sh inspect` and check that the project link points into variants. Run `./scripts/verify-tackroom.sh cli -- show alpha-skill --project "$TACKROOM_VERIFY_DIR/sample-project" --json` to confirm the CLI reads that version.
- **Preview the pack.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/install.png" -- -welcomeSeen YES -showInstall "$TACKROOM_VERIFY_DIR/fixtures/pack" -snapshotWindow sheet`. Confirm both members and the scope picker. Repeating the preview after installation should show the existing installation warning.
- **Install the pack.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/pack.png" -- -welcomeSeen YES -proposePack "$TACKROOM_VERIFY_DIR/fixtures/pack" -autoConfirm 0.2`. Inspect the two lock entries with `./scripts/verify-tackroom.sh inspect`. Reopen the overview to see the collapsed pack.
- **Check the pack's motion.** In the isolated app (launched with `open -g`), use `-motionTour pack -tourFrames <dir>` to record the first pack opening and closing, or `-tourMeter YES` to time its frames. With Reduce Motion on, members only fade.
- **Check the member rows.** After installing the pack fixture, take a snapshot with `-welcomeSeen YES -selectPack <member> -mockRowHover <another member>`. In the detail pane that member has the light grey hover of the list, and the dividers beside it are gone. Choosing another `更新方式` opens the preview; the button keeps showing the present policy until it is confirmed.
- **Inspect a pack.** After installing the fixture, run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/detail.png" -- -welcomeSeen YES -selectPack pack-one`. Check the right column for both members, the agent counts and repository binding. Repeat with `-selectProject sample-project -selectPack pack-one` to check the project counts and with `-listSearch pack-one -selectPack pack-one` to see the whole-pack warning.
- **Find shared skills.** After installing the pack fixture, run `./scripts/verify-tackroom.sh seed-shared` once. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/shared.png" -- -welcomeSeen YES -selectShared YES -selectSkill shared-only`. Expect one personal skill and the two members of the pack. Codex and DSH both read the shared skill.
- **Attach existing copies.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/attach.png" -- -welcomeSeen YES -proposeShared pack-one@adopt -autoConfirm 0.2`. Run `./scripts/verify-tackroom.sh inspect` and check that both shared originals became shortcuts and Claude Code retained its own links.
- **Switch the shared pack.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/shared-off.png" -- -welcomeSeen YES -selectPack pack-one -proposeShared pack-one@off -autoConfirm 0.2`. Verify with `./scripts/verify-tackroom.sh inspect` that the two shared shortcuts disappeared. Repeat with `pack-one@on` and a fresh image name to restore them. In `./scripts/verify-tackroom.sh cli -- status pack-one --json`, expect `globalManagement.sharedFolderEnabled` to reflect the switch, `enabledAgents` to list private switches and `agents` to list the real readers.
- **Inspect a plugin pack.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/plugin-pack.png" -- -welcomeSeen YES -selectPack tools@market:review`. Confirm the version, read-only notice and member list, with no activation or update controls.
- **Check Settings.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/settings.png" -- -welcomeSeen YES -snapshotWindow settings`. Verify display modes and CLI selection. The settings screenshot captures the full scrolling form, including rows below the window.
- **Check model and reasoning controls.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/adapter-model.png" -- -welcomeSeen YES -showAdaptation alpha-skill@claude-code -skillAssistant codex -assistantModel.codex fixture-codex -assistantEffort.codex high -snapshotWindow sheet`. Confirm the fixture model, high effort and the target agent. No real CLI runs.
- **Check an unavailable CLI.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/skill-packs/assistant-uninstalled.png" -- -welcomeSeen YES -skillAssistant agy -snapshotWindow settings`. Confirm the missing CLI message, disabled model and effort controls, and unavailable Antigravity menu item. The fixture includes only Claude and Codex commands.

## Gotchas

- Shared adoption proceeds from a preview to a verified backup, then replaces the reviewed originals with links and records the switches. On interruption the same content and permission checks apply before moving any remaining originals. Changes to a file or parent path must stop the operation. Undo restores originals only when the reviewed entries and installation still match.
- The shared folder page lists entries on disk. After switching an entry off, use Skill overview to enable it again. Project folders named `.agents/skills` keep their own scope.

- The project and pack verification flags submit one plan per run. Omit `-autoConfirm` to inspect the preview before a mutation.
- Agents may read a shared folder even when hidden. A shared project entrance has one owner and one variant at a time.
- The seed is offline. Pack membership tests use disposable local Git repositories. External CLI assistance is opt-in.
