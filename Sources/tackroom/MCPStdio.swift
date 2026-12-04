// Local MCP transport for the same queries and approval queue as the agent CLI.
import Foundation
import CoreFoundation
import TackroomKit

enum MCPStdio {
    private typealias Object = [String: Any]
    private enum InputError: LocalizedError {
        case invalid(String)
        var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil }
    }
    private static let changeFields = ["action", "subject", "reason", "agents", "skills", "project", "version", "tag"]

    private static func definition(_ name: String, _ description: String, _ fields: [String],
                                   required: [String] = []) -> Object {
        ["name": name, "description": description, "inputSchema": schema(fields, required: required)]
    }

    private static func schema(_ fields: [String], required: [String]) -> Object {
        let properties = Dictionary(uniqueKeysWithValues: fields.map { field -> (String, Object) in
            if field == "action" { return (field, ["type": "string", "enum": ProposalAction.allCases.map(\.rawValue)]) }
            if ["agents", "skills"].contains(field) { return (field, ["type": "array", "items": ["type": "string"]]) }
            if field == "limit" { return (field, ["type": "integer", "minimum": 1, "maximum": 200, "default": 30]) }
            if field == "id" { return (field, ["type": "string", "pattern": "^[0-9a-f]{8}$"]) }
            if field == "text" { return (field, ["type": "string", "minLength": 1, "maxLength": 4000]) }
            if field == "changes" {
                return (field, ["type": "array", "minItems": 2, "maxItems": 20,
                                "items": schema(changeFields, required: ["action", "subject"])])
            }
            return (field, ["type": "string", "minLength": 1])
        })
        return ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }

    private static var definitions: [Object] {
        [definition("list_skills", L("列出每個 agent 的 skill 入口及載入狀態。project 可指定絕對目錄，預設也會查詢伺服器的工作目錄（家目錄除外）。"), ["project"]),
         definition("skill_status", L("查詢各副本的範圍、管理狀態、來源及各 agent 的載入狀態。managed 對應 managementScope，globalManagement 包含停用的全域安裝。"), ["name", "project"], required: ["name"]),
         definition("read_skill", L("讀取 skill 的檔案清單和 SKILL.md。file 可指定 skill 內的相對路徑。project 可指定專案的絕對目錄。"), ["name", "file", "project"], required: ["name"]),
         definition("check_updates", L("比對全域及已登記專案的上游版本及風險。App 每 6 小時下載一次，此工具只使用本機快取。"), []),
         definition("list_activity", L("查詢最近的操作紀錄，可指定 skill 名稱及筆數。"), ["skill", "limit"]),
         definition("list_proposals", L("查詢待處理的提案及審批結果。"), []),
         definition("list_explain_requests", L("列出等待 agent 說明的 skill 與更新。"), []),
         definition("get_explain_material", L("依請求 ID 讀取 skill 或更新的差異與 Tackroom 風險檢查。資料只來自本機。"),
                    ["id"], required: ["id"]),
         definition("submit_explanation", L("依請求 ID 回覆一段 1 到 4000 字元的淺白說明。每筆請求只能回覆一次。"),
                    ["id", "text"], required: ["id", "text"]),
         definition("propose_change", L("送出請求供使用者在 Tackroom 審批。subject 是 skill 名稱或安裝來源（絕對目錄、zip 或儲存庫）。agents 指定安裝對象或單一開關對象，skills 選擇來源內的 skill，project 指定安裝或移除的專案。update 可指定 version，且要求本機未修改。tag 和 untag 必須指定 tag。"),
                    changeFields, required: ["action", "subject", "reason"]),
         definition("propose_changes", L("一次送出 2 到 20 項相關請求，供使用者在 Tackroom 逐項選擇。每項可另附理由。"),
                    ["reason", "changes"], required: ["reason", "changes"])]
    }

    private static func validate(_ input: Object, schema: Object) throws {
        guard let properties = schema["properties"] as? [String: Object],
              let required = schema["required"] as? [String], required.allSatisfy({ input[$0] != nil }) else {
            throw InputError.invalid(L("未知的工具或缺少必要參數。"))
        }
        func valid(_ s: String) -> Bool { !s.isEmpty && !s.hasPrefix("--") && !s.utf8.contains(0) }
        for (key, value) in input {
            guard let property = properties[key] else { throw InputError.invalid(L("不接受參數「\(key)」。")) }
            let invalid = InputError.invalid(L("參數「\(key)」的值無效。"))
            switch property["type"] as? String {
            case "array" where key == "changes":
                guard let changes = value as? [Any], (2...20).contains(changes.count) else {
                    throw InputError.invalid(L("一批請求須包含 2 到 20 項。"))
                }
            case "array":
                guard let array = value as? [String], array.allSatisfy(valid) else { throw invalid }
            case "integer":
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let integer = value as? Int, (1...200).contains(integer) else {
                    throw InputError.invalid(L("--limit 須為 1 到 200 的整數。"))
                }
            case "string" where key == "id":
                guard let id = value as? String, ExplainRequest.validID(id) else { throw invalid }
            case "string" where key == "text":
                guard let text = value as? String else { throw invalid }
                do { _ = try ExplainRequest.validatedText(text) }
                catch { throw InputError.invalid(error.localizedDescription) }
            default:
                guard let s = value as? String, valid(s), (property["enum"] as? [String])?.contains(s) != false else { throw invalid }
            }
        }
    }

    private static func validateChange(_ input: Object, schema: Object) throws {
        try validate(input, schema: schema)
        let action = ProposalAction(rawValue: input["action"] as! String)!
        let verb = action.rawValue
        let agents = input["agents"] as? [String] ?? []
        if action.isGlobalSetting, input["project"] != nil {
            throw InputError.invalid(L("這個請求只支援全域 skill。"))
        }
        if action.isToggle, agents.count != 1 {
            throw InputError.invalid(L("\(verb) 須在 agents 指定一個 agent，每個 agent 請分開送出。"))
        }
        for field in ["agents", "skills", "project", "version", "tag"] where input[field] != nil && !action.accepts(field) {
            throw InputError.invalid(L("\(verb) 不接受參數「\(field)」。"))
        }
        if action.isTagEdit {
            guard let tag = input["tag"] as? String else { throw InputError.invalid(L("請指定 tag。")) }
            do { _ = try Proposal.tagName(tag) }
            catch { throw InputError.invalid(error.localizedDescription) }
        }
        if let project = input["project"] as? String, !project.hasPrefix("/") {
            throw InputError.invalid(L("project 必須是絕對目錄路徑。"))
        }
    }

    /// Used by both stdin and the MCP tool, before publishing anything to the queue.
    static func batch(_ input: [String: Any], agent: String) throws -> [Proposal] {
        try validate(input, schema: schema(["reason", "changes"], required: ["reason", "changes"]))
        let changes = input["changes"] as! [Any]
        let reason = input["reason"] as! String
        let itemSchema = schema(changeFields, required: ["action", "subject"])
        return try changes.enumerated().map { index, value in
            let fields = value as? Object ?? [:]
            let label = [fields["action"], fields["subject"]].compactMap { $0 as? String }.joined(separator: " ")
            do {
                try validateChange(fields, schema: itemSchema)
                let kind = try proposalKind(action: fields["action"] as! String, subject: fields["subject"] as! String,
                                            targets: fields["agents"] as? [String] ?? [], skills: fields["skills"] as? [String] ?? [],
                                            projectPath: (fields["project"] as? String).map { URL(fileURLWithPath: $0).standardizedFileURL.path },
                                            version: fields["version"] as? String, tag: fields["tag"] as? String)
                return Proposal(agent: agent, kind: kind, reason: reason, itemReason: fields["reason"] as? String)
            } catch {
                throw InputError.invalid(L("第 \(index + 1) 項「\(label)」：\(error.localizedDescription)"))
            }
        }
    }

    static func batchIDs(_ proposals: [Proposal]) -> [String: Any] {
        ["batch": proposals.first?.batch ?? "", "ids": proposals.map(\.id)]
    }

    private static func arguments(tool: String, input: Object, agent: String?) throws -> [String] {
        guard let spec = definitions.first(where: { $0["name"] as? String == tool }),
              let schema = spec["inputSchema"] as? Object else {
            throw InputError.invalid(L("未知的工具或缺少必要參數。"))
        }
        if tool == "propose_change" { try validateChange(input, schema: schema) }
        else { try validate(input, schema: schema) }
        var args: [String]
        switch tool {
        case "list_skills": args = ["list"]
        case "skill_status": args = ["status", input["name"] as! String]
        case "read_skill":
            args = ["show", input["name"] as! String]
            if let file = input["file"] as? String { args += ["--file", file] }
        case "check_updates": args = ["updates", "--no-fetch"]
        case "list_activity":
            args = ["activity"]
            if let skill = input["skill"] as? String { args += ["--skill", skill] }
            if let limit = input["limit"] as? Int { args += ["--limit", String(limit)] }
        case "list_proposals": args = ["proposals"]
        case "propose_change":
            args = ["propose", input["action"] as! String, input["subject"] as! String, "--reason", input["reason"] as! String]
            if let version = input["version"] as? String { args += ["--version", version] }
            if let tag = input["tag"] as? String { args += ["--tag", tag] }
            for value in input["agents"] as? [String] ?? [] { args += ["--for", value] }
            for value in input["skills"] as? [String] ?? [] { args += ["--skill", value] }
            if let agent { args += ["--as", agent] }
        default: throw InputError.invalid(L("未知的工具或缺少必要參數。"))
        }
        if let project = input["project"] as? String {
            guard project.hasPrefix("/") else { throw InputError.invalid(L("project 必須是絕對目錄路徑。")) }
            args += ["--project", project]
        } else if ["list_skills", "skill_status", "read_skill"].contains(tool), let here = workingProject {
            // Agents usually work inside a project: include its skills unless told otherwise.
            args += ["--project", here]
        }
        return args + ["--json"]
    }

    /// Who the client says it is (MCP `clientInfo.name`), as one of Tackroom's
    /// agent ids when it is a known one. Self-reported: shown as such in the app.
    nonisolated(unsafe) static var clientName: String?

    static func agentID(fromClient raw: String) -> String? {
        let name = raw.lowercased()
        let known: [(String, String)] = [("claude", "claude-code"), ("codex", "codex"), ("cursor", "cursor"),
                                         ("opencode", "opencode"), ("gemini", "gemini-cli"), ("antigravity", "antigravity"),
                                         ("deepseek", "deepseek"), ("dsh", "deepseek"), ("copilot", "copilot"), ("devin", "devin"),
                                         ("openclaw", "openclaw"), ("hermes", "hermes"), ("cline", "cline"), ("kiro", "kiro"),
                                         ("factory", "droid"), ("qwen", "qwen-code"), ("goose", "goose"), ("auggie", "augment"),
                                         ("junie", "junie"), ("kimi", "kimi"), ("openhands", "openhands"), ("qoder", "qoder")]
        if let hit = known.first(where: { name.contains($0.0) }) { return hit.1 }
        let cleaned = String(name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || "-_. ".unicodeScalars.contains($0) }.prefix(40))
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The folder the agent started this server in, when it looks like a project
    /// (not the home folder or the disk root), so lookups include its skills.
    static var workingProject: String? {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path
        let home = Paths.home.standardizedFileURL.path
        return cwd == "/" || cwd == home ? nil : cwd
    }

    private static func explain(_ tool: String, input: Object, agent: String) throws -> Object {
        guard let spec = definitions.first(where: { $0["name"] as? String == tool }),
              let schema = spec["inputSchema"] as? Object else {
            throw InputError.invalid(L("未知的工具或缺少必要參數。"))
        }
        try validate(input, schema: schema)
        let service = ExplainService()
        do {
            let data: Data
            switch tool {
            case "list_explain_requests":
                data = try explainJSON(service.list())
            case "get_explain_material":
                data = try explainJSON(service.material(input["id"] as! String))
            default:
                let answer = try service.answer(input["id"] as! String, text: input["text"] as! String, agent: agent)
                data = try explainJSON(ExplanationReceipt(answer))
            }
            return toolResult(String(decoding: data, as: UTF8.self), failed: false)
        } catch { return toolResult(error.localizedDescription, failed: true) }
    }

    private static func call(_ params: Object, explicitAgent: String?) throws -> Object {
        guard let tool = params["name"] as? String, let input = (params["arguments"] ?? Object()) as? Object else {
            throw InputError.invalid("Expected tool name and arguments object")
        }
        let agent = explicitAgent ?? ProcessInfo.processInfo.environment["TACKROOM_AGENT"] ?? clientName
        if ["list_explain_requests", "get_explain_material", "submit_explanation"].contains(tool) {
            return try explain(tool, input: input, agent: agent ?? "agent")
        }
        if tool == "propose_changes" {
            let requests = try batch(input, agent: agent ?? "agent")
            do {
                let proposals = try ProposalQueue().submitBatch(requests)
                let data = try JSONSerialization.data(withJSONObject: batchIDs(proposals), options: [.sortedKeys])
                return toolResult(String(decoding: data, as: UTF8.self), failed: false)
            } catch { return toolResult(error.localizedDescription, failed: true) }
        }
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = try arguments(tool: tool, input: input, agent: agent)
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return toolResult(String(decoding: data, as: UTF8.self), failed: process.terminationStatus != 0)
    }

    private static func toolResult(_ text: String, failed: Bool) -> Object {
        ["content": [["type": "text", "text": text]], "isError": failed]
    }

    static func serve(explicitAgent: String?) {
        var initialized = false
        while let line = readLine() {
            var reply: Object = ["jsonrpc": "2.0", "id": NSNull()]
            do {
                let message = try JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed)
                guard let request = message as? Object, request["jsonrpc"] as? String == "2.0",
                      let method = request["method"] as? String else { throw InputError.invalid("Invalid request") }
                guard let id = request["id"] else { continue } // notifications never receive a reply
                reply["id"] = id
                let params = request["params"] as? Object ?? [:]
                switch method {
                case "initialize":
                    let supported = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
                    guard let version = params["protocolVersion"] as? String else { throw InputError.invalid("protocolVersion") }
                    if let info = params["clientInfo"] as? Object, let name = info["name"] as? String {
                        clientName = agentID(fromClient: name)
                    }
                    reply["result"] = ["protocolVersion": supported.contains(version) ? version : supported[0],
                                       "capabilities": ["tools": Object()], "serverInfo": ["name": "tackroom", "version": "0.2.2"]] as Object
                    initialized = true
                case "ping": reply["result"] = Object()
                case "tools/list" where initialized: reply["result"] = ["tools": definitions]
                case "tools/call" where initialized: reply["result"] = try call(params, explicitAgent: explicitAgent)
                default: reply["error"] = ["code": -32601, "message": "Method unavailable"]
                }
            } catch InputError.invalid(let message) {
                reply["error"] = ["code": reply["id"] is NSNull ? -32600 : -32602, "message": message]
            } catch let error as NSError {
                let parse = error.domain == NSCocoaErrorDomain && error.code == 3840
                reply["error"] = ["code": parse ? -32700 : -32603, "message": parse ? "Parse error" : "Tool execution failed"]
            }
            if var data = try? JSONSerialization.data(withJSONObject: reply) {
                data.append(0x0a)
                FileHandle.standardOutput.write(data)
            }
        }
    }
}
