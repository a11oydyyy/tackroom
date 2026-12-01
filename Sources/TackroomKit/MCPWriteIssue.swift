import Foundation

enum MCPWriteIssue: Error, LocalizedError, Equatable {
    case unsafeCodex, changed, externalUndo, invalidName, invalidSnippet, unsupported, exists, missingClaude
    case oldClaude, remoteClaude, legacyLaunch, missingExecutable(String), discardConflict, rollbackConflict(String)
    case relativeKeyedArgument, keyedLoaderOption(String)
    case secretHTTP, secretArgument, sse, missingSecret, keychain, launcher, plugin, scope, io, claude

    var errorDescription: String? {
        switch self {
        case .unsafeCodex: L("這段 Codex 設定無法安全修改，請直接編輯設定檔。")
        case .changed: L("設定檔剛被改過，請重新預覽")
        case .rollbackConflict(let path): L("設定檔剛被改過，請重新預覽。衝突副本已保留在 \(path)")
        case .externalUndo: L("已在 Tackroom 以外被修改，無法恢復")
        case .invalidName: L("名稱需為 1 到 64 個英文字母、數字、底線或連字號。")
        case .invalidSnippet: L("無法讀取這段 MCP 設定。請貼上一個 JSON 或 TOML 項目。")
        case .unsupported: L("這份 MCP 設定含有目前無法轉換的欄位。")
        case .exists: L("這個 agent 已使用同一個 MCP 名稱。")
        case .missingClaude: L("找不到 Claude Code 的命令列工具。")
        case .secretHTTP: L("目前無法加入含有連線金鑰的網路 MCP。")
        case .secretArgument: L("參數中含有密碼，請改用環境變數")
        case .relativeKeyedArgument: L("含金鑰的 MCP 請以完整路徑指定程式檔")
        case .keyedLoaderOption(let name): L("含金鑰的 MCP 無法同時設定 \(name)")
        case .oldClaude: L("請先更新 Claude Code")
        case .remoteClaude: L("關閉將刪除 Claude Code 為其保存的登入資料，請在 Claude Code 中停用。")
        case .legacyLaunch: L("這是舊版 MCP 啟動設定，請重新加入此伺服器。")
        case .missingExecutable(let command): L("找不到 \(command)，請填寫完整路徑")
        case .discardConflict: L("MCP 設定已變更，無法安全放棄。待處理紀錄已保留。")
        case .sse: L("Codex 不支援 SSE 連線方式。")
        case .missingSecret: L("鑰匙圈找不到這份 MCP 啟動設定，請重新貼上設定。")
        case .keychain: L("無法存取 MCP 的鑰匙圈項目。")
        case .launcher: L("無法啟動 MCP 的本機程式。")
        case .plugin: L("隨 plugin 附帶的 MCP 由 plugin 管理。")
        case .scope: L("目前僅能修改全域的 MCP 設定。")
        case .io: L("無法讀取或寫入 MCP 設定。")
        case .claude: L("Claude Code 未能完成 MCP 變更。")
        }
    }
}
