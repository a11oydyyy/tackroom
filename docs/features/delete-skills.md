# Delete skills

Delete takes a skill away from every agent Tackroom may write for and moves its files to the Trash, after a preview that lists each agent and path affected. Remove from agent takes one copy away and leaves the others. Both can be restored from the page subtitle or from History.

## Sub-features

- `delete-entry` offers 「刪除…」 in the detail toolbar (trash icon), the detail 「⋯」 menu, the row's right-click menu, the multi-select panel (「刪除 N 個…」), and ⌫ or ⌘⌫ in the focused list.
- `delete-preview` shows which agents stop loading the skill and every link or folder that changes; the confirm button reads 「移到垃圾桶」.
- `delete-managed` removes the links to a managed skill and trashes its store copy; unmanaged copies of the same name are removed in the same confirmation as a second step of one batch.
- `delete-unmanaged` keeps a copy of each unmanaged folder in the store, then trashes it; a link into the user's own folder is removed and the folder left alone.
- `delete-undo` restores from the page subtitle's 「復原…」 (a preview first) or from History; several skills deleted together restore with 「全部恢復」.
- `remove-from-agent` appears when a skill can be taken from some agents and not others: per agent for managed skills (switching off), per folder for unmanaged ones, named by the agents reading that folder.

## How to get to it (user POV)

- Select a skill and click the trash icon at the top right of the detail pane, or open 「⋯」 and choose 「刪除…」.
- Right-click a row (or a multi-selection) and choose 「刪除…」 or 「從 agent 移除」.
- With the list focused, press ⌫.
- Launch `TackroomApp` in isolated mode with `-proposeDelete <a,b> [-autoConfirm <seconds>]`, or `-proposeDelete <name>@<n>` for the n-th 「從 agent 移除」 choice.

## Driving it with scripts/verify-tackroom.sh

Preconditions:

- `./scripts/verify-tackroom.sh doctor` passes and `seed` has run.
- `alpha-skill` is an unmanaged folder in `$TACKROOM_VERIFY_DIR/home/.claude/skills/alpha-skill`.

- **Preview deletion.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/delete-skills/preview.png" -- -selectSkill alpha-skill -proposeDelete alpha-skill`. PNG shows the sheet with the affected agents and 「移到垃圾桶」; `inspect` shows the folder unchanged.
- **Confirm deletion.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/delete-skills/deleted.png" -- -selectSkill alpha-skill -proposeDelete alpha-skill -autoConfirm 2 -snapshotDelay 6`. PNG shows the next skill selected and the page subtitle 「已刪除 alpha-skill · 復原…」.
- **Verify the Trash and the record.** Run `./scripts/verify-tackroom.sh inspect`. `.claude/skills/alpha-skill` is gone, `$TACKROOM_VERIFY_DIR/home/.Trash` holds it, the store has `repairs/<id>/0` with the saved folder, and `git log` shows `刪除 alpha-skill`.

## Gotchas

- Skills that ship with an agent and copies inside a project are not offered for deletion; a project's Tackroom installs keep 「從此專案移除…」.
- 「從 agent 移除」 is hidden when every agent reads the same folder; deleting is then the only way to remove it.
- Re-run `seed` after a confirmed deletion before repeating the preview.
