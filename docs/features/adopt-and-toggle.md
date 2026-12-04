# Adopt and toggle

Adopt and toggle moves a skill into Tackroom's git-backed store (`~/.tackroom/store`), replaces agent copies with symlinks, and lets the user toggle agents or undo changes via History.

## Sub-features

- `adopt-preview` displays the plan preview before moving any files.
- `adopt-confirm` moves the skill into `.tackroom/store`, writes `tackroom.lock`, creates symlinks, and commits to git.
- `adopt-trash` moves replaced non-managed copies to `.Trash` (`$TACKROOM_HOME/.Trash` when isolated).
- `toggle-switch` turns a managed skill on or off per agent via symlinks.
- `toggle-overflow` folds agents that are off into a `+N` chip when the `使用的 agent` row has no room for every icon, and opens the full set in place.

## How to get to it (user POV)

- Open a non-managed skill in `TackroomApp` and click `交由 Tackroom 管理`, then confirm in the bottom-right preview sheet.
- Click an agent's icon in the `使用的 agent` row of the skill's detail pane. Color means on, grey means off; an icon Tackroom cannot change shakes and says why.
- With more agents than fit on one line, click the `+N` chip at the end of the `使用的 agent` row; click `收起` to fold them again.
- Launch `TackroomApp` in isolated mode with `-proposeAdopt <skill> -autoConfirm <seconds>`.

## Driving it with scripts/verify-tackroom.sh

Preconditions:

- `./scripts/verify-tackroom.sh doctor` passes and `seed` has run.
- `alpha-skill` is an unmanaged folder in `$TACKROOM_VERIFY_DIR/home/.claude/skills/alpha-skill`.

- **Preview adoption.** Open the adoption preview without confirming. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/adopt-and-toggle/adopt-preview.png" -- -proposeAdopt alpha-skill -appearance light`. PNG captures the preview sheet and `inspect` shows `.tackroom/store` does not exist yet.
- **Confirm adoption.** Adopt `alpha-skill` in isolated mode. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/adopt-and-toggle/adopt-confirmed.png" -- -proposeAdopt alpha-skill -autoConfirm 2 -appearance light`. PNG captures the updated window.
- **Verify store and symlinks.** Inspect isolated state and CLI status. Run `./scripts/verify-tackroom.sh inspect` and `./scripts/verify-tackroom.sh cli -- status alpha-skill --json`. `tackroom.lock` contains `alpha-skill`, `.claude/skills/alpha-skill` is a symlink into `.tackroom/store/skills/alpha-skill`, `.Trash` holds the replaced original folder, and `git log` shows the `[gui]` commit.
- **Fold extra agents.** Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/adopt-and-toggle/agents-folded.png" -- -welcomeSeen YES -selectSkill alpha-skill -agentRowExpanded NO -mockAgents Windsurf,Kiro,Cline,Amp,Goose,Zed,Roo,Kilo,Warp,Junie,Qodo,Trae`, then the same with `-agentRowExpanded YES` into `agents-expanded.png`. The first PNG shows every agent that is on plus a `+N` chip; the second shows every agent, wrapped, and `收起`. In the isolated app, click an off agent that is visible, and confirm it stays in place.

## Gotchas

- `alpha-skill` is already adopted after the confirm step; run `./scripts/verify-tackroom.sh seed` before re-running the preview step.
- `-mockAgents` adds read-only agents for the screen only: a known agent id (`kiro`, `zed`, …) adds that agent with its icon, any other name a made-up one; they cannot be switched on.
- Every known agent has an icon: its app's icon when the app is installed, otherwise the one in `Resources/AgentIcons` (copied into the app by `scripts/build-app.sh`; a build run from `.build` reads the source folder). `-mockAgents` with every id shows them all.
- Do not test adoption outside `TACKROOM_HOME` or real skills will be moved into `~/.tackroom/store` and `~/.Trash`.
