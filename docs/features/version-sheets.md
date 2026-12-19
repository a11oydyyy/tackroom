# Version sheets

A managed global skill whose agents read different copies shows one receipt per copy on its detail page: the shared version (共用版), an agent's own version kept in the store (`<agent> 獨立版` or `<agent> 適配版`), and an old copy left in an agent's own folder (`<agent> 舊檔案`, unmanaged, only when its text differs). One receipt is on show at a time. When there are no switchable versions, the copy on display has one chosen stub or one latched key, named 共用版 (managed), 專案版 (a project's copy) or 目前版本 (anything else). Global copies keep their labels on project pages. A lone receipt offers no version actions.

## Sub-features

- `sheets-stubs` (default) shows each copy as a ticket stub along the receipt's top edge. The chosen stub is part of the receipt and has a punched hole; the others are faint until the pointer rests on them. Names shorten, then become icons, as the column narrows.
- `sheets-machine` shows a 1970s adding machine with a latching key for each copy. The chosen receipt feeds out from under the tear bar.
- `machineLamp` lights when an agent reads two different versions or the skill has an open fault (broken shortcut, outside edits, duplicate load, faulty SKILL.md or differing copies). Updates and inactivity leave it dark. It blinks twice when it lights or opens lit, then stays on. Reduce Motion skips the blink. Hover to read the reasons.
- When even the icons cannot fit, the selected version stays visible. The ellipsis menu lists the remaining versions by name. With Reduce Motion enabled, the punch, paper roll and key caps change state without sliding or bouncing.
- `sheets-head` shows the actual readers. Selecting a receipt changes only the document. Every action opens the normal Plan preview and requires confirmation.
- `改回共用版` resets a managed variant or redirects the selected old copy through `planResolveCopy`. `用這份當共用版` also publishes its contents to the shared original and is unavailable for an external original. A second folder with identical contents remains untouched. The separate command for consolidating all matching copies keeps its existing scope.
- A reset saves edited files and local adaptation instructions in private store state under a unique receipt ID. Only fingerprints enter the Git receipt. Activity undo verifies the current lock, archive and destinations before restoring contents, then restores global and project links. A new file at the destination blocks undo.

## How to get to it (user POV)

- Select a managed skill that an agent reads in a different version. Click a stub (or a key) to show that copy. Rest the pointer on an action for what it does.
- Settings → 一般 → 版本切換 chooses 票根 or 加算機 (stored as `versionSwitcher`: `stubs` or `machine`).

## Driving it with scripts/verify-tackroom.sh

Preconditions: Run `seed` in an isolated home and check `doctor`.

- Single copy: capture `-snapshotHeadless YES -selectSkill alpha-skill -versionSwitcher stubs` and repeat with `machine`. Check beta-skill too. Add `-selectProject sample-project` and check proj-skill (專案版) and alpha-skill (目前版本).
- Lamp: capture `-snapshotHeadless YES -selectSkill shared-diff -versionSwitcher machine -showHint machineLamp`. Expect an amber lamp and a 副本不同 hint. For alpha-skill expect a dark lamp. For a managed single copy, hover the key or stub for 所有 agent 讀取同一份內容.
- Multiple versions: adopt `alpha-skill` (`-proposeAdopt alpha-skill -autoConfirm 0.3`), turn on Codex (`-selectSkill alpha-skill -proposeSwitch codex@on -autoConfirm 0.3`) and create a Codex variant (`-proposeVariant alpha-skill@codex -autoConfirm 0.3`). Edit the variant's `SKILL.md` and add a different `alpha-skill` folder under `home/.cursor/skills` for an old copy.
- In the isolated fixture, `-showSheet shared|variant:<agent>|stray:<agent>` opens a receipt. Use `-versionSwitcher machine` for the adding machine. Opening a receipt does not change files.
- Add `-proposeDistribution revert -snapshotWindow versionPlan` to preview returning to the shared version. Verify the original link and edits remain. To confirm in this fixture, replace `-snapshotWindow versionPlan` with `-autoConfirm 0.3`. Check `cli -- status alpha-skill --json` and the actual link. Use `-proposeDistribution undo -autoConfirm 0.3` and verify the original edits and links.
- Repeat with two identical old copies in `.cursor/skills` and `.gemini/config/skills` that differ from the shared original. Choose `-showSheet stray:cursor`. Preview and confirm `revert` and `promote` separately, undoing each. The Antigravity folder must remain a directory and retain its contents.

### Multi-file receipts

Start with `seed --version-files` and follow the adoption and Codex variant steps above.
Capture `-snapshotHeadless YES -selectSkill alpha-skill -showSheet shared -versionSwitcher stubs`,
then `-showSheet variant:codex -versionSwitcher machine`. Repeat at `-snapshotCompact YES`.
The selected stub, label and punch must stay together at the paper edge. All three
file tabs, including the underline under SKILL.md, belong inside the paper even
when wrapping. The machine's tear bar must stay above them. Before the fork,
check that a skill with one copy (`-selectSkill alpha-skill`) shows its lone stub or key with the tabs inside the paper too.

## Gotchas

- Plugin and built-in copies show 目前版本. With no copy there is no switcher. An unmanaged shared-diff exercises the lamp, and needs a managed original to exercise switching.
- Duplicate entries with identical content can trigger 重複載入 alone. Only different content read by the same agent warrants the more specific warning.
