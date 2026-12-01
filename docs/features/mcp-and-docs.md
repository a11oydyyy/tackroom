# MCP and docs

The MCP page shows configured servers with masked secret values. Switch user-scope servers on and off in Codex and local stdio servers in Claude Code, copy a server between them, or paste a configuration and add it to both in one preview. The Docs page shows agent instruction files such as `CLAUDE.md` and allows editing them.

## Sub-features

- `mcp-cli` lists configured MCP servers per agent while masking secret values (`tackroom mcp list --json`).
- `mcp-ui` renders the `MCP` page and supports a confirmed batch of switches or adds, with one Activity entry and an undo preview.
- `docs-ui` renders the `文件` page listing global and project instruction files.

## How to get to it (user POV)

- Select `MCP` in the `TackroomApp` sidebar.
- Select `文件` in the `TackroomApp` sidebar to browse and edit instruction files.
- Run `tackroom mcp list [--project <folder>] [--json]` in a terminal.

## Driving it with scripts/verify-tackroom.sh

Preconditions:

- `./scripts/verify-tackroom.sh doctor` passes and `seed` has run.
- The seed defines `demo-mcp` in Claude Code, `demo-codex` in Codex, and a stand-in Claude CLI under the seeded home.

- **List MCP servers safely.** Query MCP inventory as JSON. Run `./scripts/verify-tackroom.sh cli -- mcp list --json`. Exit code `0` and stdout includes `"name": "demo-mcp"` for `"agent": "claude-code"` with `"variables": ["DEMO_TOKEN"]` and zero secret values.
- **Render MCP view.** Capture the MCP tab. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/mcp-and-docs/mcp.png" -- -selectMCP 1 -appearance light`. `sips` reports valid PNG dimensions.
- **Switch and restore.** Select `demo-mcp` or `demo-codex`, select 關閉, then choose 預覽變更… and confirm. Verify the relevant row shows 關著 and Activity contains one new entry. Choose 恢復 in Activity, review and confirm, then verify the server is on again.
- **Add both agents.** Open the `+` sheet and paste `{"example":{"command":"/usr/bin/echo","args":["ok"]}}`. Select both agents, preview and confirm. Both files should contain the new server, with one Activity entry. Undo removes both entries.
- **Undo a remote add for both agents.** Add `{"example":{"type":"http","url":"https://example.com/mcp"}}` to Claude Code and Codex. Open its Activity undo preview and confirm. The preview warns that the Claude Code entry stays, and the new Activity entry records only the Codex reversal.
- **Review a Keychain launch.** Open the `+` sheet and paste the contents of `$TACKROOM_VERIFY_DIR/fixtures/mcp-keychain-preview.json`. Select Codex and preview. The Keychain card shows `/usr/bin/echo preview` and the two environment names. Cancel the preview to leave the configuration as it was.
- **Render Docs view.** Capture the Docs tab. Run `./scripts/verify-tackroom.sh snapshot "$TACKROOM_VERIFY_DIR/artifacts/mcp-and-docs/docs.png" -- -selectDocs 1 -appearance light`. `sips` reports valid PNG dimensions.

## Gotchas

- `MCPInventory` flags hardcoded credentials in `plaintext_secrets` by key name only; never place real tokens in seeded test fixtures.
- Claude Code writes require a CLI that supports reading `mcp add-json` from stdin. Use Claude Code itself to disable an HTTP or SSE configuration.
- The launcher for a secret-backed server uses the executable path reviewed by Tackroom and a fixed search PATH. A server saved with the earlier launcher format must be added again.
- Project-scoped MCP servers require passing `--project <folder>` to `tackroom mcp list`.

### MCP 寫入與續作

每個目標以「現有設定／停放紀錄／未設定」核對預覽前後的狀態。Codex 直接替換指定表格內的行。Claude Code 停放時先寫停放紀錄，再核對目前的金鑰與鑰匙圈中的副本。核對相符才請 CLI 移除設定。放回時先由 CLI 寫入，再清除停放紀錄。中斷若留下設定與停放紀錄同時存在，續作只接受這份計畫對應的組合。每次寫入前檢查目的狀態及所需的鑰匙圈項目。所有目標驗證完成後記一筆 Activity，恢復時以反向計畫再做一次比對。

放棄中斷的 MCP 操作時，先在同一把寫入鎖下核對已完成的步驟及中斷時正在執行的步驟。後續步驟保留原狀。原狀與鑰匙圈項目保留，暫存的停放紀錄會清理。已套用的目標會寫入 Activity。設定與停放紀錄若同時存在，會以實際設定判斷操作是否完成。遇到無法辨識的狀態時會保留待處理紀錄。

混合新增的復原預覽會標明須保留的 Claude Code 遠端項目。執行與續作只處理預覽中的其他項目。Activity 按原紀錄的操作編號記下已復原的項目，往後預覽會略過這些項目。若放棄中斷的復原，只記錄已套用的項目。
