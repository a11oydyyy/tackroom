> [!IMPORTANT]
> **AI Development Disclosure**<br>
> The source code and documentation of Tackroom are produced primarily by AI agents (Anthropic Claude and OpenAI Codex). The maintainer's role is limited to setting the product's overall direction. We believe software developed by AI agents should be clearly disclosed as such and distinguished from software developed by humans.

# Tackroom

**One place to see, switch and safely update the skills of every AI coding agent on your Mac.**

Tackroom is a native macOS app for [Agent Skills](https://agentskills.io) (folders with a `SKILL.md`). Claude Code, Codex, Antigravity, Cursor and others each read skills from their own folders, and the same skill often ends up copied, outdated or changed in several places. Tackroom shows the copies side by side. It can keep a common version, maintain agent-specific versions and activate them globally or in selected projects.

> **Early preview (0.2).** It works on the author's Mac every day, but expect rough edges. Back up anything you care about, and read the preview Tackroom shows before you confirm a change.

[繁體中文說明在下方](#繁體中文)

![Tackroom: every skill and which agents use it](docs/overview.png)

## What it does

- **Overview.** Every skill each agent loads, where it comes from, and whether the copies differ, are loaded twice, or are broken links.
- **Manage.** Tackroom keeps managed skills in the Git repository at `~/.tackroom/store`. Give an agent its own version when its tools or instructions differ. Use Settings to show or hide agents without changing their files.
- **Projects.** Register a folder in the sidebar. For each agent, choose global activation or one or more projects. A project uses a locally excluded link by default. Turn off Git exclusion to create an independent copy you can commit.
- **Skill packs.** Skills from a common repository appear together. Click a pack name for agent switches, members, an alias and update settings in the right column. The chevron expands the list. You can pin a version or opt into automatic updates. Select several personal skills to group old copies and bind the pack to an upstream repository.
- **Plugins.** Inspect the plugin providing a skill and compare duplicate names. Make an independent copy to customize it. Plugin files stay under their original manager.
- **Install.** Paste a GitHub repository, folder or `SKILL.md` link, or enter `owner/repo`. Click Fetch or press Return, review the skills and risks, then click Install. A pack created from a GitHub folder checks that folder for new members. Local folders and `.zip` files also work.
- **Progress.** Scans, downloads, previews, merges and writes show the current operation. The bar counts steps or items when the total is known.
- **Review updates.** Tackroom checks upstream every 6 hours and separates the author's changes from your own edits. When both changed, it can merge them, keep yours, or take the new version. Risky additions (scripts that run, network calls, reading keys, instructions to hide things from you) are flagged in plain words.
  ![Reviewing an update](docs/update-review.png)
- **Notice outside changes.** If a managed skill is edited outside Tackroom, you see the difference and choose to keep or restore it.
- **Undo.** Review changes in History and restore supported operations individually or as a batch.
- **Agent requests.** Agents can look skills up and *propose* changes with the `tackroom` command line or the local MCP server, one at a time or several on one card; nothing changes until you agree in the app. An agent can also explain a skill or an update in plain words, shown next to Tackroom's own risk check.
- **Create and share.** Write a new skill in the app, export a skill list for a friend to install with a preview, and optionally keep `CLAUDE.md`, `AGENTS.md` and `GEMINI.md` alike.
- **Also:** an MCP overview with user-scope switches and batch adding for Claude Code and Codex, your instruction files (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`) with in-app editing, tags, and frequently used skills counted from conversation logs (names only; can be turned off).
- **Languages:** 繁體中文, 简体中文 and English.

## Supported agents

| Agent | Global skill folder Tackroom writes to | Status |
|---|---|---|
| Claude Code | `~/.claude/skills` | read and write |
| Codex | `~/.codex/skills` | read and write |
| Antigravity | `~/.gemini/config/skills` | read and write |
| DeepSeek Harness | `~/.dsh/skills` | read and write |
| Cursor | `~/.cursor/skills` | read and write |
| OpenCode | `~/.config/opencode/skills` | read and write |
| Gemini CLI | `~/.gemini/skills` | read and write |
| GitHub Copilot, Devin CLI | — | read only, shown when installed |
| OpenClaw, Hermes Agent, Cline, Kiro, Factory Droid, Amp, Roo Code, Kilo Code, Qwen Code, Trae, Goose, Augment, Junie, Continue, Crush, Zed, Warp, Kimi Code, OpenHands, Qoder, Mistral Vibe | — | read only, shown when installed |

Every agent is shown with its own icon: the icon of its app when the app is installed, otherwise the official mark that ships with Tackroom (sources in [`Resources/AgentIcons/SOURCES.md`](Resources/AgentIcons/SOURCES.md); names and logos are trademarks of their owners).

Several agents also read each other's folders (Cursor and OpenCode read `~/.claude/skills`, for example). Tackroom models this, and the preview says which other agents a change reaches. The folders and precedence rules for each agent are in [`Sources/TackroomKit/Adapters.swift`](Sources/TackroomKit/Adapters.swift) and can be overridden in `~/.tackroom/adapters.toml`.

## Requirements

- macOS 13 Ventura or later, Apple silicon or Intel (Tackroom 0.2.5 and later)
- Xcode 16 or later (Swift 6) to build from source
- `git` (comes with the Xcode command line tools)

## Build and run

```bash
git clone https://github.com/a11oydyyy/tackroom.git
cd tackroom
./scripts/build-app.sh      # builds build/Tackroom.app, signed locally (no Apple account needed)
open build/Tackroom.app
```

The app is not notarized yet. If you download a prebuilt copy instead of building it, macOS will say it cannot verify the developer. Try to open it once, then go to **System Settings › Privacy & Security**, click **Open Anyway** next to the message about Tackroom, and confirm (on macOS 14 you can also right-click the app and choose **Open**). Choose the universal download for Apple silicon or Intel. The smaller Intel download is for Intel Macs only. For signing and notarizing a release, see [docs/RELEASING.md](docs/RELEASING.md).

Starting with 0.2.4, choose **Tackroom › Check for Updates…** or use Settings to review a new version and install it. You can turn off daily checks in Settings. If you have 0.2.3 or earlier, quit Tackroom and replace it once with the [latest preview](https://github.com/a11oydyyy/tackroom/releases). Skill pack update settings are independent.

Optional: in **Settings › Agent command line tool**, install `tackroom` into `~/.local/bin` so agents can look up skills and send requests.

### Connect an agent via MCP

Set the local MCP server command to the absolute path of `Tackroom.app/Contents/Resources/tackroom`, with arguments `["mcp", "serve"]` (stdio). The tools are `list_skills`, `skill_status`, `read_skill`, `check_updates`, `list_activity`, `propose_change`, `propose_changes`, `list_proposals`, `list_explain_requests`, `get_explain_material`, and `submit_explanation`. `check_updates` compares cached versions that the app downloads every six hours. Agents can request an update when the managed skill has no local edits, request pinning or unpinning, and request adding or removing a tag. Use `propose_changes` for 2–20 related changes with a shared reason. It returns a batch ID and each proposal ID. The user reviews them on one card and chooses which items to approve. The agent can check each outcome by ID in `list_proposals`.

Choose **Get Agent Explanation** in a skill's “⋯” menu or an update review, then paste the copied prompt into your connected agent. The agent reads the local material with `get_explain_material` and posts its answer with `submit_explanation`. Waiting requests are listed by `list_explain_requests` and expire after 24 hours. Explanations are for reference. Use Tackroom's risk check to decide whether to apply an update.

The sender shown on a request is the name the agent's MCP client reports when it connects (shown as "claims to be…", since it cannot be verified). To set it yourself, add the environment variable `TACKROOM_AGENT=<agent id>` (for example `codex` or `claude-code`) to the server entry; it wins over the reported name. Without a `project`, `list_skills`, `skill_status`, and `read_skill` also look at the folder the agent started the server in.

## How it keeps your files safe

- Review skill changes in the app. A confirmed automatic update policy authorizes future updates and new members for that pack. Conflicts and high-risk changes wait for review.
- Confirmed upstream removals disable the skill. Choose to keep it locally during the next 14 days. After that, a successful online check can move an unchanged retired copy to Trash.
- Tackroom uses links or independent project copies for skills. It changes user-scope MCP settings in Claude Code and Codex only after you review and confirm the plan. Recognized MCP secrets added through Tackroom go to the macOS Keychain. Other agents, project MCP settings and plugin MCP settings are read-only.
- macOS may request Keychain access again after an app update. If an MCP server using the Tackroom launcher fails to start, unlock the login Keychain and use Keychain Access to review the Tackroom MCP item’s access for the updated launcher at `~/.tackroom/bin/tackroom`.
- Agents can only propose changes; you approve them in the app.
- Tackroom contacts skill sources for installs and updates. App update checks fetch a signed feed from GitHub. [Sparkle](https://sparkle-project.org/) verifies the feed and downloaded archive. Its license is included in the app.
- Optional CLI assistance passes skill text and adaptation instructions to the selected tool, which may use its online service. Choose a CLI, model and reasoning effort in Settings, or override them for a merge or adaptation. Missing CLIs are disabled. Automatic re-adaptation requires separate permission for each skill and agent and keeps the choices you confirmed.

## Development

```bash
swift test                        # unit tests (they only use temporary folders)
./scripts/verify-loaded.sh        # compares Tackroom's list with what each agent really loads
./scripts/check-localization.sh   # lists interface text missing a translation
```

- `Sources/TackroomKit/`: all logic (scanning, agent rules, store, operations, updates).
- `Sources/TackroomApp/`: SwiftUI interface.
- `Sources/tackroom/`: the command line tool for agents.
- `Localization/`: translations. Traditional Chinese is the source text and doubles as the key.

## Known limitations

- Preview builds are locally signed and have not been notarized by Apple.
- Support for the read-only agents above follows each agent's documentation (and the agent table of the `skills` command line) and has not been tested on a real install.

## License

[MIT](LICENSE)

---

## 繁體中文

> [!IMPORTANT]
> **AI 開發聲明**<br>
> 本專案之程式碼與文件主要由 AI Agent（Anthropic Claude 與 OpenAI Codex）完成，維護者僅負責制定產品的整體方向。我們認為，由 AI Agent 開發的軟體應予以明確標示，並與人類開發的軟體有所區分。

**在一個地方看清、開關並安全更新 Mac 上每個 AI 程式 agent 的 skill。**

Tackroom 是 macOS 原生 app，管理 [Agent Skills](https://agentskills.io)（含 `SKILL.md` 的資料夾）。Claude Code、Codex、Antigravity、Cursor 等各自從不同資料夾讀 skill，同一個 skill 常常被複製好幾份、版本不同或被改過。Tackroom 會並排列出各份 skill。你可以保留通用版，為個別 agent 建立適配版，並選擇全域開啟或只在指定專案開啟。

> **早期預覽版（0.2）。** 作者每天在用，但仍可能有不完善的地方。重要資料請先備份，確認任何變更前請看過 Tackroom 列出的預覽。

**功能**：總覽各 agent 載入的 skill 與問題（副本不同、重複載入、捷徑失效）；納入管理後為各 agent 開關；從 GitHub、資料夾或 .zip 安裝（全域或單一專案），安裝前檢查風險；每 6 小時檢查上游更新，分開顯示作者的變更與你的修改，可合併；發現 Tackroom 以外的修改；可在「紀錄」中檢視變更並恢復支援的操作；agent 可透過命令列或本機 MCP 送出請求（可一次送多項），你同意才執行，也可請 agent 用白話解釋 skill 或更新；可在 app 內寫新 skill、匯出 skill 清單給朋友、讓 CLAUDE.md／AGENTS.md／GEMINI.md 保持一致；另有 MCP 總覽（可開關 Claude Code 和 Codex 的全域 MCP，也可一次加入兩者）、指令文件編輯、標籤、常用 skill（只數名字，可關閉）；介面支援繁體中文、简体中文、English。

**支援的 agent**：可讀寫 Claude Code、Codex、Antigravity、DeepSeek Harness、Cursor、OpenCode、Gemini CLI；僅能檢視（依各家官方文件，未經實機測試，安裝後才會列出）GitHub Copilot、Devin CLI、OpenClaw、Hermes Agent、Cline、Kiro、Factory Droid、Amp、Roo Code、Kilo Code、Qwen Code、Trae、Goose、Augment、Junie、Continue、Crush、Zed、Warp、Kimi Code、OpenHands、Qoder、Mistral Vibe。每個 agent 都以自己的圖示顯示：已安裝其 app 時使用 app 圖示，否則使用 Tackroom 內附的官方標誌（來源見 `Resources/AgentIcons/SOURCES.md`；名稱與標誌為各自所有者的商標）。

**系統需求**　Tackroom 0.2.5 起支援 macOS 13 Ventura 以上（Apple 晶片或 Intel）。通用版適用於兩種晶片，Intel 專用版檔案較小。

**建置**　從原始碼建置需 Xcode 16 以上。執行 `./scripts/build-app.sh` 後開啟 `build/Tackroom.app`。這個 app 目前還沒有經過 Apple 公證，第一次開啟時先試著打開一次，再到「系統設定 › 隱私權與安全性」按「強制打開」並確認（macOS 14 也可以在 app 上按右鍵選「打開」）。正式簽章與公證的步驟見 docs/RELEASING.md。MCP 請求顯示的送出者是 agent 連線時自己報的名字；也可以在 MCP 設定加環境變數 `TACKROOM_AGENT=<agent 代號>` 指定。

**專案與技能包**

在側邊欄登記專案。每個 agent 可選擇全域或多個專案，開啟其中一種會關閉另一種。專案預設使用捷徑並加入 Git 本機排除規則。關閉排除即可建立可提交的獨立副本。設定中可顯示或隱藏 agent，既有檔案會保留。

同一倉庫的 skill 會合併顯示。點包名可在右欄檢視成員、設定別名、整包切換、固定版本或開啟自動更新。點箭頭可展開清單。手動複製的 skill 可多選後組包，再綁定上游倉庫。外掛提供的 skill 會標明來源，若要自訂，可建立獨立副本。

貼上 GitHub 倉庫、資料夾或 `SKILL.md` 網址後，點「取得」或按 Return，檢視內容和風險後再點「安裝」。從資料夾建立的技能包只會在該資料夾內尋找新增成員。掃描、下載、預覽、合併與寫入時會顯示進度，已知總數時會列出步驟或項目數。

**確認與更新**

技能包預設手動更新。確認開啟自動更新後，Tackroom 會套用該包的更新及新增成員，遇到衝突或高風險變更則等候檢視。確認上游移除的成員會先停用，14 天內可選擇保留為本機副本。期限過後，成功檢查上游時才會將未變更的副本移到垃圾桶。

**安全原則**：確認前不做任何變更；移除的檔案放進垃圾桶；保管區是 git repo，紀錄可以恢復；skill 透過增刪捷徑管理；Claude Code 和 Codex 的全域 MCP 設定只有在預覽並確認後才會寫入；透過 Tackroom 加入 MCP 時，偵測到的金鑰會存入 macOS 鑰匙圈；安裝與更新 skill、檢查與下載 Tackroom 新版時會連網。

**更新 Tackroom**　從 0.2.4 起，可在「Tackroom → 檢查更新…」或「設定」查看新版說明並安裝。預設每天向 GitHub 檢查一次，可在設定關閉。使用 0.2.3 或更早版本，請先結束程式並手動換成[新版](https://github.com/a11oydyyy/tackroom/releases)。技能包的更新設定獨立運作。

啟用 CLI 輔助時，所選工具會收到技能文件或適配說明，可能使用線上服務。自動重新適配需為各 skill 和 agent 另行授權。

更新 Tackroom 後，macOS 可能要求重新授權鑰匙圈。如果使用 Tackroom 啟動器的 MCP 無法啟動，請解鎖登入鑰匙圈，在「鑰匙圈存取」核對 Tackroom MCP 項目對更新後啟動器 `~/.tackroom/bin/tackroom` 的存取權。

授權：MIT。
