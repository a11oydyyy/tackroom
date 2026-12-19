> [!IMPORTANT]
> **AI Development Disclosure**<br>
> The source code and documentation of Tackroom are produced primarily by AI agents (Anthropic Claude and OpenAI Codex). The maintainer's role is limited to setting the product's overall direction. We believe software developed by AI agents should be clearly disclosed as such and distinguished from software developed by humans.

<p align="center">
  <img src="docs/app-icon.png" width="112" height="112" alt="Tackroom app icon">
</p>

# Tackroom

**See which skills your AI coding agents use on your Mac.**

Tackroom brings [Agent Skills](https://agentskills.io) from Claude Code, Codex, Cursor and other agents into one native macOS app. When two agents use different copies of the same skill, you can read both, keep one shared version or give an agent its own version. Choose where each skill is active and review changes before applying them.

[Download for macOS](https://github.com/a11oydyyy/tackroom/releases) · [Installation](#build-and-run) · [繁體中文](#繁體中文)

**Preview release** · macOS 13 or later · Apple silicon and Intel. Back up important files and read the proposed changes before confirming. The app is locally signed and has not been notarized by Apple.

![Tackroom showing the shared version of release-notes alongside a Codex adaptation](docs/overview.png)

## What it does

- **Find a skill.** Search across agents and projects. Spot broken links, duplicate loads and copies that have drifted apart.
- **Read and compare.** Switch between versions with ticket stubs or an adding machine. Search the text with ⌘F, follow headings and copy instructions or code.

  <details>
  <summary>See text search, tables and checklists</summary>

  ![Finding a word in a skill with a table and checklist](docs/skill-reader.png)

  </details>

- **Manage versions.** Tackroom keeps managed skills in a local Git repository at `~/.tackroom/store`. An agent can use the shared skill, follow updates with its own adaptation or keep an independent version. You can review a merge back into the shared version.
- **Projects.** Register a folder in the sidebar. For each agent, choose global activation or one or more projects. A project uses a locally excluded link by default. Turn off Git exclusion to create an independent copy you can commit.
- **Skill packs.** Skills from a common repository appear together. Click a pack name for agent switches, members, an alias and update settings in the right column. The chevron expands the list. You can pin a version or opt into automatic updates. Select several personal skills to group old copies and bind the pack to an upstream repository.
- **Plugins.** Inspect the plugin providing a skill and compare duplicate names. Make an independent copy to customize it. Plugin files stay under their original manager.
- **Install.** Paste a GitHub repository, folder or `SKILL.md` link, or enter `owner/repo`. Click Fetch or press Return, review the skills and risks, then click Install. A pack created from a GitHub folder checks that folder for new members. Local folders and `.zip` files also work.
- **Track changes.** The control you clicked shows progress. If an operation fails, its message appears with the affected item.
- **Review updates.** Tackroom checks upstream every 6 hours and separates the author's changes from your own edits. When both changed, it can merge them, keep yours, or take the new version. Risky additions (scripts that run, network calls, reading keys, instructions to hide things from you) are flagged in plain words.

  ![Reviewing the lines added and removed by an update before applying it](docs/update-review.png)

- **Notice outside changes.** If a managed skill is edited outside Tackroom, you see the difference and choose to keep or restore it.
- **Undo.** Review changes in History and restore supported operations individually or as a batch.
- **Agent requests.** Agents can look skills up and *propose* changes with the `tackroom` command line or the local MCP server, one at a time or several on one card; nothing changes until you agree in the app.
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
- A recent Xcode with Swift 6 to build from source (tested with Xcode 27.3)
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

Set the local MCP server command to the absolute path of `Tackroom.app/Contents/Resources/tackroom`, with arguments `["mcp", "serve"]` (stdio). The tools are `list_skills`, `skill_status`, `read_skill`, `check_updates`, `list_activity`, `propose_change`, `propose_changes` and `list_proposals`. `check_updates` compares cached versions that the app downloads every six hours. Agents can request an update when the managed skill has no local edits, request pinning or unpinning, and request adding or removing a tag. Use `propose_changes` for 2–20 related changes with a shared reason. It returns a batch ID and each proposal ID. The user reviews them on one card and chooses which items to approve. The agent can check each outcome by ID in `list_proposals`.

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

**在 Mac 上查看每個 AI 程式助理實際使用哪一份 skill。**

Tackroom 是管理 [Agent Skills](https://agentskills.io) 的 macOS 原生 App。當 Claude Code、Codex 和 Cursor 讀到不同副本時，你可以切換版本、比較內容，決定要共用一份、為個別 agent 保留適配版，或只在指定專案啟用。

[下載 macOS 預覽版](https://github.com/a11oydyyy/tackroom/releases) · [安裝與建置](#build-and-run)

目前為預覽版，請先備份重要檔案，確認前仔細核對變更內容。

![用加算機切換共用版與 Codex 適配版](docs/version-switcher.png)

- **查看與閱讀**　找出重複載入、捷徑失效及副本不同的項目。用票根或加算機切換版本，按 ⌘F 搜尋內文，選取段落或拷貝程式碼。
- **版本與使用範圍**　為單一 agent 建立不跟隨共用版更新的獨立版，或將修改合併回共用版。管理前會先列出受影響的檔案。
- **安裝與更新**　從 GitHub、資料夾或 ZIP 安裝。每 6 小時檢查來源更新，分開列出作者的變更與你的修改。可在「紀錄」復原支援的操作。
- **Agent 請求**　透過命令列或本機 MCP 送出單筆或批次提案，由你在 App 內決定是否套用。
- **日常管理**　建立 skill、匯出清單、編輯指令文件、管理 Claude Code 和 Codex 的全域 MCP 設定。介面支援繁體中文、简体中文和 English。

**支援的 agent**：可讀寫 Claude Code、Codex、Antigravity、DeepSeek Harness、Cursor、OpenCode、Gemini CLI；僅能檢視（依各家官方文件，未經實機測試，安裝後才會列出）GitHub Copilot、Devin CLI、OpenClaw、Hermes Agent、Cline、Kiro、Factory Droid、Amp、Roo Code、Kilo Code、Qwen Code、Trae、Goose、Augment、Junie、Continue、Crush、Zed、Warp、Kimi Code、OpenHands、Qoder、Mistral Vibe。每個 agent 都以自己的圖示顯示：已安裝其 app 時使用 app 圖示，否則使用 Tackroom 內附的官方標誌（來源見 `Resources/AgentIcons/SOURCES.md`；名稱與標誌為各自所有者的商標）。

**系統需求**　Tackroom 0.2.5 起支援 macOS 13 Ventura 以上（Apple 晶片或 Intel）。通用版適用於兩種晶片，Intel 專用版檔案較小。

**建置**　從原始碼建置需支援 Swift 6 的近期版 Xcode（已用 Xcode 27.3 驗證）。執行 `./scripts/build-app.sh` 後開啟 `build/Tackroom.app`。這個 app 目前還沒有經過 Apple 公證，第一次開啟時先試著打開一次，再到「系統設定 › 隱私權與安全性」按「強制打開」並確認（macOS 14 也可以在 app 上按右鍵選「打開」）。正式簽章與公證的步驟見 docs/RELEASING.md。MCP 請求顯示的送出者是 agent 連線時自己報的名字；也可以在 MCP 設定加環境變數 `TACKROOM_AGENT=<agent 代號>` 指定。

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
