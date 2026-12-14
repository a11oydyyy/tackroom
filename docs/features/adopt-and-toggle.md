# Adopt and toggle

Tackroom can manage a local skill in its store or keep a linked skill in its original folder. Each file change has a preview. Confirm it to apply the change or cancel to leave the files alone.

## Sub-features

- `adopt-preview` displays the plan preview before moving any files.
- `adopt-confirm` moves the skill into `.tackroom/store`, writes `tackroom.lock`, creates symlinks, and commits to git.
- `adopt-trash` moves replaced non-managed copies to `.Trash` (`$TACKROOM_HOME/.Trash` when isolated).
- `adopt-permissions` compares copies with identical content and different permissions. The user chooses a source and previews the result. Activity can restore the original modes.
- `repair-link` redirects eligible broken personal shortcuts to an existing skill folder with the same name.
- `toggle-switch` previews a change to one agent. After a global switch, Tackroom updates affected readers and their project views, the lock and Activity.
- `toggle-overflow` keeps active agents and warnings visible. The `+N` chip shows the remaining agents.

## How to get to it (user POV)

- Select a skill. The actions below its description let you manage it, compare different versions, dismiss a reminder or restore it. A working external link can stay in place. For a broken personal link, choose `重新定位…` and select the matching folder.
- Click `未管理` below the skill name (it lights up under the pointer), or choose `納入 Tackroom 管理…` in the `…` menu. For equal files with different permissions, choose which copy to use, then check the affected paths and shared readers before confirming. If access is denied, reveal the path in Finder, check permissions and retry.
- For an unmanaged skill, `啟用…` or `停用…` starts the required steps. If you must choose a version, compare the files first. Confirm each preview separately. Cancel any preview to stop there.
- In `使用的 agent`, each agent is one icon: full colour when on, grey when off, half-lit with a ring when it reads the skill through another folder. Rest the pointer on an icon for its name and state, and click it to open a preview. The shared folder has its own icon at the end of the row and may keep a skill readable even when the agent's own switch is off. Use `+N` and `收起` to expand or collapse the row.
- Launch `TackroomApp` in isolated mode with `-proposeAdopt <skill> -autoConfirm <seconds>`.

## Driving it with scripts/verify-tackroom.sh

Preconditions:

- `./scripts/verify-tackroom.sh doctor` passes and `seed` has run.
- `alpha-skill` is an unmanaged folder in `$TACKROOM_VERIFY_DIR/home/.claude/skills/alpha-skill`.

- **Prepare extra cases.** Run `./scripts/verify-tackroom.sh seed-actions` after a fresh seed. In the commands below, use `-welcomeSeen YES -offscreen YES` to keep the isolated app in the background.
- **Compare permissions.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/adopt-and-toggle/modes.png" -- -selectSkill mode-only -proposeAdopt mode-only -welcomeSeen YES`. Check the two paths and the permissions of `SKILL.md`. Add `-permissionCopy 1` to preview the first copy. Neither preview changes the originals. To verify the write, add `-autoConfirm 0.2` and check that both links resolve to the stored file with mode 600.
- **Check links.** Preview `-selectSkill demo-linked -proposeAdopt demo-linked` and confirm the text says the source will stay in place. For `-selectSkill broken-link`, check that repair, removal and dismissal appear together. Add `-repairFrom "$TACKROOM_VERIFY_DIR/fixtures/broken-link"` to preview the target. After confirmation, `readlink "$TACKROOM_VERIFY_DIR/home/.claude/skills/broken-link"` should name that folder.
- **Preview adoption.** Open the adoption preview without confirming. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/adopt-and-toggle/adopt-preview.png" -- -proposeAdopt alpha-skill -appearance light`. PNG captures the preview sheet and `inspect` shows the original Claude folder is unchanged.
- **Confirm adoption.** Adopt `alpha-skill` in isolated mode. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/adopt-and-toggle/adopt-confirmed.png" -- -proposeAdopt alpha-skill -autoConfirm 2 -appearance light`. PNG captures the updated window.
- **Verify store and symlinks.** Inspect isolated state and CLI status. Run `./scripts/verify-tackroom.sh inspect` and `./scripts/verify-tackroom.sh cli -- status alpha-skill --json`. `tackroom.lock` contains `alpha-skill`, `.claude/skills/alpha-skill` is a symlink into `.tackroom/store/skills/alpha-skill`, `.Trash` holds the replaced original folder, and `git log` shows the `[gui]` commit.
- **Preview and confirm a switch.** After adopting `alpha-skill`, run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/adopt-and-toggle/switch.png" -- -selectSkill alpha-skill -proposeSwitch codex@on -welcomeSeen YES`. Check that Codex has no new link. Repeat with `-autoConfirm 0.2`, then with `codex@off` and the same delay. Verify each step with `./scripts/verify-tackroom.sh cli -- status alpha-skill --json`. Claude stays enabled throughout.
- **Fold extra agents.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/adopt-and-toggle/agents-folded.png" -- -welcomeSeen YES -selectSkill alpha-skill -agentRowExpanded NO -mockAgents Windsurf,Kiro,Cline,Amp,Goose,Zed,Roo,Kilo,Warp,Junie,Qodo,Trae`, then the same with `-agentRowExpanded YES` into `agents-expanded.png`. The first PNG shows all active agents and a `+N` chip on one line. The second shows every icon and `收起`.

## Gotchas

- `alpha-skill` is already adopted after the confirm step; run `./scripts/verify-tackroom.sh seed` before re-running the preview step.
- `-mockAgents` adds read-only agents for the screen only: a known agent id (`kiro`, `zed`, …) adds that agent with its icon, any other name a made-up one; they cannot be switched on.
- Every known agent has an icon: its app's icon when the app is installed, otherwise the one in `Resources/AgentIcons` (copied into the app by `scripts/build-app.sh`; a build run from `.build` reads the source folder). `-mockAgents` with every id shows them all.
- Do not test adoption outside `TACKROOM_HOME` or real skills will be moved into `~/.tackroom/store` and `~/.Trash`.
