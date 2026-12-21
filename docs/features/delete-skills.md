# Delete skills

Delete takes a skill away from every agent Tackroom may write for and moves its files to the Trash, after one preview of affected agents, members and projects. Remove from agent takes one copy away and leaves the others. Both can be restored from the page subtitle or from History.

## Sub-features

- `delete-entry` offers 「刪除…」 in the detail toolbar (trash icon), the detail 「⋯」 menu, the row's right-click menu, the multi-select panel (「刪除 N 個…」), and ⌫ or ⌘⌫ in the focused list.
- `delete-preview` shows what will stop loading. A shortcut-only change says 「移除」 and keeps its target. Actual files move to the Trash.
- `delete-pack` opens one review from the last menu item 「刪除整包…」 or the pack toolbar. It includes the complete subscription, even when filtered. Suggested groups, plugins and project pages have no whole-pack delete.
- `delete-projects` lists registered projects by ID, resolved path and affected agents, distinguishing links from copies. Project-only installs stay separate.
- `delete-partial` identifies surviving readers under 「仍會保留」 and reveals their locations in Finder. Hover over an agent for paths. The result names the readers that remain, and their row stays visible with a lock.
- `delete-managed` removes the links to a managed skill and trashes its store copy; unmanaged copies of the same name are removed in the same confirmation as a second step of one batch.
- `delete-unmanaged` keeps a copy of each unmanaged folder in the store, then trashes it; a link into the user's own folder is removed and the folder left alone.
- `delete-undo` restores from the page subtitle's 「復原刪除…」, or ⌘Z while it shows (a preview first), or from History. Several skills deleted together restore with 「全部恢復」.
- `remove-from-agent` appears when a skill can be taken from some agents and not others: per agent for managed skills (switching off), per folder for unmanaged ones, named by the agents reading that folder.

## How to get to it (user POV)

- Select a managed pack and click the trash icon, or right-click its header and choose 「刪除整包…」.
- Select a skill and click the trash icon at the top right of the detail pane, or open 「⋯」 and choose 「刪除…」.
- Right-click a row (or a multi-selection) and choose 「刪除…」 or 「從 agent 移除」.
- With the list focused, press ⌫.
- Launch `TackroomApp` in isolated mode with `-proposeDelete <a,b> [-autoConfirm <seconds>]`, or `-proposeDelete <name>@<n>` for the n-th 「從 agent 移除」 choice.

## Driving it with scripts/verify-tackroom.sh

Preconditions:

- `./scripts/verify-tackroom.sh doctor` passes and `seed` has run.
- `alpha-skill` is an unmanaged folder in `$TACKROOM_VERIFY_DIR/home/.claude/skills/alpha-skill`.

- **Pack.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/delete-skills/install.png" -- -snapshotHeadless YES -proposePack "$TACKROOM_VERIFY_DIR/fixtures/pack" -autoConfirm 0.4`, then `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/delete-skills/pack.png" -- -snapshotHeadless YES -selectPack pack-one -proposeDelete pack:pack-one`. Check both names and the trash icon. Repeat with `-autoConfirm 1` and use 「復原刪除…」 in a live isolated window to restore both.
- **Project.** After adopting alpha-skill, run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/delete-skills/activate.png" -- -snapshotHeadless YES -proposeProject alpha-skill@codex -autoConfirm 0.4`. Preview alpha-skill. Confirm the project row shows a shortcut, then check the link and Git exclusion disappear and return together after undo.
- **Read-only reader.** In a fresh fixture, run `mkdir -p "$TACKROOM_VERIFY_DIR/home/.hermes/skills"` and `cp -R "$TACKROOM_VERIFY_DIR/home/.claude/skills/alpha-skill" "$TACKROOM_VERIFY_DIR/home/.hermes/skills/"`. Preview and confirm as below. Check Hermes remains, with a lock, Finder action and named undo. Repeat with `-appearance dark -snapshotCompact YES -verifyReducedMotion YES`.
- **Motion.** In a separate test bundle with the seeded home, run `-selectSkill alpha-skill -motionTour delete,undoDelete -tourMeter YES -tourTrace YES`. Verify two new commits with `./scripts/verify-tackroom.sh inspect`. Use `-tourFrames <empty folder>` in a separate run instead of the meter. Only an isolated home can confirm the undo. Inspect the card, selection, count and restoration in sequence.
- **Preview deletion.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/delete-skills/preview.png" -- -selectSkill alpha-skill -proposeDelete alpha-skill`. PNG shows the sheet with the affected agents and 「移到垃圾桶」; `inspect` shows the folder unchanged.
- **Confirm deletion.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/delete-skills/deleted.png" -- -selectSkill alpha-skill -proposeDelete alpha-skill -autoConfirm 2 -snapshotDelay 6`. PNG shows the next skill selected and the page subtitle 「已刪除 alpha-skill　復原刪除… ⌘Z」.
- **Verify the Trash and the record.** Run `./scripts/verify-tackroom.sh inspect`. `.claude/skills/alpha-skill` is gone, `$TACKROOM_VERIFY_DIR/home/.Trash` holds it, the store has `repairs/<id>/0` with the saved folder, and `git log` shows `刪除 alpha-skill`.

## Gotchas

- Skills shipped by an agent and separately installed project skills are excluded. Project-local installations keep 「從此專案移除…」.
- 「從 agent 移除」 is hidden when every agent reads the same folder; deleting is then the only way to remove it.
- Re-run `seed` after a confirmed deletion before repeating the preview.

### Delete and restore invariants

- Preview binds the full managed pack membership, every affected global receipt, and each registered project, Git root, entrance path and link target or copy fingerprint. A filtered list never defines the membership of a managed pack. A plugin or an unavailable member cannot be silently dropped. Project-local installations have their own receipts and never participate.
- Confirm → check the affected projects and receipts under the writer before the first change → detach the reviewed project entrances and reconcile their Git exclusions → remove global links and managed files → drop that skill's original receipt in one patch → commit. A single journal owns these steps. There is no intermediate receipt with missing deployments and no separate scope undo. An unmanaged copy still has its own repair plan.
- Each completed plan is durable. On failure stop, report completed plans and the failed item, and leave any started journal resumable. Resume verifies completed entrances and only replays the current step. A competing writer or a changed entrance never authorizes deleting a replacement.
- Restore in reverse commit order. Recover base and variants before reattaching project links or exact copies, then publish the original receipt without restoring private CLI grants. Occupied project entrances block restore. The same batch ID covers every member.
- A successful write and the post-write scan drive the row exit. Failed writes refresh actual state. A changed page, pick or interaction cancels selection transfer. Surviving readers keep their row.
