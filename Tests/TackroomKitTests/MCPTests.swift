import Foundation
import Testing
@testable import TackroomKit

/// Fake secrets planted in every format; none may come out of the reader.
let fakeSecrets = [
    "ghp_FAKEfakeFAKEfakeFAKEfake1234567890",
    "sk-FAKEFAKEFAKEFAKEFAKE1234",
    "supersecretpassword-123",
    "xoxb-FAKE-1234567890-abcdef",
    "Bearer FAKEtokenFAKEtokenFAKE1234",
    "AIzaFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE12",
]

struct MCPBox {
    let box: Sandbox
    let adapters: [HarnessAdapter]

    init() throws {
        let b = try Sandbox()
        box = b
        adapters = DefaultAdapters.all.map { a in
            var a = b.adapt(a)
            let fix: (String) -> String = { $0.hasPrefix("~/") ? b.path(String($0.dropFirst(2))) : $0 }
            a.mcpFiles = a.mcpFiles.map(fix)
            a.mcpPluginFiles = a.mcpPluginFiles.map(fix)
            return a
        }
        try write(".claude.json", """
        {"mcpServers": {
          "github": {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-github"], "env": {"GITHUB_TOKEN": "\(fakeSecrets[0])"}},
          "docs": {"type": "http", "url": "https://docs.example.com/mcp?api_key=\(fakeSecrets[2])"}
        },
         "projects": {"\(box.path("repo"))": {"mcpServers": {"local-db": {"command": "db-mcp", "args": ["--password", "\(fakeSecrets[2])"]}},
                                              "disabledMcpServers": ["local-db"]}}}
        """)
        try write(".codex/config.toml", """
        model = "x"
        [mcp_servers.github]
        command = "npx"
        args = ["-y", "@modelcontextprotocol/server-github@1.2.0"]
        env = { GITHUB_TOKEN = "\(fakeSecrets[0])" }

        [mcp_servers.openai]
        url = "https://api.example.com/mcp"
        bearer_token_env_var = "OPENAI_KEY"

        [mcp_servers.slack]
        command = "slack-mcp"
        enabled = false
        [mcp_servers.slack.env]
        SLACK_BOT_TOKEN = "\(fakeSecrets[3])"
        SLACK_TEAM = "T123"

        [plugins."tools@market"]
        enabled = true
        """)
        try write(".codex/plugins/cache/market/tools/1.0.0/.mcp.json", #"{"mcpServers": {"old": {"command": "x"}}}"#)
        try write(".codex/plugins/cache/market/tools/1.10.0/.mcp.json", #"{"mcpServers": {"tools-server": {"command": "y", "enabled": false}}}"#)
        try write(".gemini/config/mcp_config.json", """
        {"mcpServers": {"search": {"serverUrl": "https://search.example.com/mcp", "headers": {"Authorization": "\(fakeSecrets[4])"}},
                        "maps": {"command": "uvx", "args": ["maps-mcp"], "env": {"MAPS_API_KEY": "\(fakeSecrets[5])"}, "disabled": true}}}
        """)
        try write(".gemini/config/plugins/notion/mcp_config.json", #"{"mcpServers": {"notion": {"serverUrl": "https://mcp.notion.com/mcp"}}}"#)
        try write(".dsh/profiles/desktop/cordis.patch.yml", """
        # user patch
        - id: agent-default-model
          config:
            model: x
        - insert:
            - id: memory-my-server
              name: '@deepseek-ai/dsh-mcp-client'
              config:
                serverName: memory
                transport: stdio
                command: npx
                args: ['-y', 'memory-mcp@latest']
                env:
                  MEMORY_TOKEN: '\(fakeSecrets[1])'
                  SAFE_TOKEN: '${credential:MEMORY}'
                cwd: !!js process.cwd()
        - id: mcp
          name: '@deepseek-ai/dsh-mcp-manager'
          config:
            servers:
              github:
                transport: stdio
                command: npx
                args: ['-y', '@modelcontextprotocol/server-github']
                env:
                  GITHUB_TOKEN: '${credential:GITHUB_TOKEN}'
        """)
    }

    /// Cursor, OpenCode (JSONC, command as a list) and Gemini CLI.
    func writeMoreAgents() throws {
        try write(".cursor/mcp.json", """
        {"mcpServers": {"linear": {"url": "https://mcp.linear.app/sse", "headers": {"Authorization": "\(fakeSecrets[4])"}}}}
        """)
        try write(".config/opencode/opencode.jsonc", """
        {
          // comments are allowed here
          "$schema": "https://opencode.ai/config.json",
          "mcp": {
            "fs": { "type": "local", "command": ["npx", "-y", "fs-mcp"], "environment": { "FS_TOKEN": "\(fakeSecrets[1])" } },
            /* a remote one, switched off */
            "docs": { "type": "remote", "url": "https://docs.example.com/mcp", "enabled": false }
          }
        }
        """)
        try write(".gemini/settings.json", """
        {"mcpServers": {"github": {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-github"],
                                   "env": {"GITHUB_TOKEN": "$GITHUB_TOKEN"}}}, "security": {}}
        """)
    }

    func write(_ rel: String, _ text: String) throws {
        let url = box.root.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

private final class MCPTestBundleMarker: NSObject {}

@Suite struct MCPTests {
    private typealias RPC = [String: Any]

    private func call(_ tool: String, _ arguments: RPC) -> RPC {
        ["method": "tools/call", "params": ["name": tool, "arguments": arguments]]
    }

    private func command(_ arguments: [String], in box: Sandbox) -> Process {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        // The tackroom built alongside this test bundle (any configuration or scratch path).
        let built = Bundle(for: MCPTestBundleMarker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("tackroom")
        process.executableURL = FileManager.default.isExecutableFile(atPath: built.path)
            ? built : root.appendingPathComponent(".build/debug/tackroom")
        process.arguments = arguments
        process.currentDirectoryURL = box.root
        process.environment = ProcessInfo.processInfo.environment.merging([
            "TACKROOM_HOME": box.root.path, "HOME": box.root.path, "CFFIXED_USER_HOME": box.root.path,
            "XDG_CONFIG_HOME": box.root.appendingPathComponent(".config").path, "TACKROOM_LANG": "zh-Hant",
            "TACKROOM_AGENT": "qa", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
        ]) { _, value in value }
        process.standardError = FileHandle.nullDevice
        return process
    }

    @Test(arguments: [false, true], [false, true])
    func rewrittenURLIsRefusedBeforeFetch(warmCache: Bool, conditional: Bool) throws {
        let t = try OpsBox()
        let mirror = try Upstream(in: t.box)
        let remote = "https://upstream.invalid/skills.git"
        let plan = t.ops.planAdd(SkillFinder.find(in: mirror.dir.path), harnesses: [], source: "git:" + remote)
        try t.ops.execute(plan)
        let checker = UpdateChecker(store: t.ops.store, home: t.box.root)
        let cache = checker.cacheDir(for: remote, ref: nil)
        if warmCache {
            try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Git(directory: t.box.root).run(["clone", "-q", "--", mirror.url, cache.path])
            try Git(directory: cache).run(["remote", "set-url", "origin", remote])
        }

        let config = t.box.path("gitconfig")
        let trace = t.box.path("git-trace.log")
        let git = Git(directory: t.box.root)
        let rewrite = conditional ? t.box.path("rewrite.gitconfig") : config
        try git.run(["config", "--file", rewrite, "url.\(mirror.url).insteadOf", remote])
        if conditional {
            let realRoot = try #require(Paths.realpath(t.box.root.path))
            let cachePath = cache.path.replacingOccurrences(of: t.box.root.path, with: realRoot)
            try git.run(["config", "--file", config, "includeIf.gitdir:\(cachePath)/.git.path", rewrite])
        }
        let process = command(["updates", "--json"], in: t.box)
        process.environment?["GIT_CONFIG_GLOBAL"] = config
        process.environment?["GIT_TRACE"] = trace
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        let rows = try #require(JSONSerialization.jsonObject(with: data) as? [RPC])
        try #require(rows.count == 1)
        #expect(rows.first?["status"] as? String == "failed")
        let log = try String(contentsOfFile: trace, encoding: .utf8)
        #expect(log.contains("git remote get-url origin"))
        #expect(!log.contains("git fetch"))
        #expect(!log.contains("git clone"))
        #expect(!log.contains("git-upload-pack"))
        #expect(FileManager.default.fileExists(atPath: cache.path) == warmCache)
    }

    @Test func cacheUsesOriginWithACustomCloneDefault() throws {
        let t = try OpsBox()
        let up = try Upstream(in: t.box)
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: up.dir.path), harnesses: [], source: "git:" + up.url))
        let config = t.box.path("gitconfig")
        try Git(directory: t.box.root).run(["config", "--file", config, "clone.defaultRemoteName", "upstream"])
        for args in [["updates", "--json"], ["updates", "--no-fetch", "--json"]] {
            let process = command(args, in: t.box)
            process.environment?["GIT_CONFIG_GLOBAL"] = config
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
            let rows = try #require(JSONSerialization.jsonObject(with: data) as? [RPC])
            #expect(rows.first?["status"] as? String == "current")
        }
        let checker = UpdateChecker(store: t.ops.store, home: t.box.root)
        let git = Git(directory: checker.cacheDir(for: up.url, ref: nil))
        #expect(try git.run(["remote"]) == "origin\n")
    }

    @Test func cacheFetchAndStoreReadsIgnoreInheritedGitRepositoryPaths() throws {
        let t = try OpsBox()
        let up = try Upstream(in: t.box)
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: up.dir.path), harnesses: [], source: "git:" + up.url))
        let checker = UpdateChecker(store: t.ops.store, home: t.box.root)
        #expect(checker.run().scopedStatus[UpdateScopeKey(name: "tk-up", project: nil)] == .current)
        let dev = t.box.root.appendingPathComponent("developer")
        try Git(directory: t.box.root).run(["clone", "-q", "--", up.url, dev.path])
        let developerGit = Git(directory: dev)
        let gitDir = dev.appendingPathComponent(".git")
        let before = try developerGit.run(["rev-parse", "HEAD"])
        let branch = try developerGit.run(["symbolic-ref", "HEAD"])
        let index = gitDir.appendingPathComponent("index")
        let originalIndex = try Data(contentsOf: index)
        try up.write("skills/tk-up/SKILL.md", "---\nname: tk-up\ndescription: v2\n---\nNew instructions.\n")
        try up.commit("update skill")

        for commandAndStatus in [("updates", "update"), ("activity", "")] {
            let process = command([commandAndStatus.0, "--json"], in: t.box)
            process.environment?.merge([
                "GIT_DIR": gitDir.path, "GIT_WORK_TREE": dev.path, "GIT_COMMON_DIR": gitDir.path,
                "GIT_INDEX_FILE": index.path, "GIT_OBJECT_DIRECTORY": gitDir.appendingPathComponent("objects").path,
                "GIT_ALTERNATE_OBJECT_DIRECTORIES": gitDir.appendingPathComponent("objects").path,
                "GIT_NAMESPACE": "unrelated", "GIT_CEILING_DIRECTORIES": t.box.root.path,
            ]) { _, replacement in replacement }
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
            let rows = try #require(JSONSerialization.jsonObject(with: data) as? [RPC])
            if commandAndStatus.0 == "updates" {
                #expect(rows.first?["status"] as? String == commandAndStatus.1)
            } else {
                #expect(rows.first?["title"] as? String == L("安裝 \("tk-up")"))
            }
        }
        #expect(try developerGit.run(["rev-parse", "HEAD"]) == before)
        #expect(try developerGit.run(["symbolic-ref", "HEAD"]) == branch)
        #expect(try Data(contentsOf: index) == originalIndex)
    }

    @Test(arguments: [3, 160])
    func partialCacheHydrationUsesOneFetchRegardlessOfFileCount(_ count: Int) throws {
        let t = try OpsBox()
        let up = try Upstream(in: t.box)
        let git = Git(directory: up.dir)
        try git.run(["config", "uploadpack.allowFilter", "true"])
        try git.run(["config", "uploadpack.allowAnySHA1InWant", "true"])
        for i in 0..<count {
            try up.write("skills/tk-up/references/doc-\(i).md", "Unique document \(i)\n")
        }
        try up.commit("add docs")
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: up.dir.path), harnesses: [], source: "git:" + up.url))
        let trace = t.box.path("git-trace.log")
        let process = command(["updates", "--json"], in: t.box)
        process.environment?["GIT_TRACE"] = trace
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        let rows = try #require(JSONSerialization.jsonObject(with: data) as? [RPC])
        #expect(rows.first?["status"] as? String == "current")

        let log = try String(contentsOfFile: trace, encoding: .utf8)
        let fetches = log.split(separator: "\n").filter { $0.contains("built-in: git fetch ") }
        #expect(fetches.count == 2)
        #expect(fetches.filter { $0.contains("--stdin") }.count == 1)
    }

    @Test func cliAndMCPReportProjectUpdateRows() throws {
        let fixture = try ProjectUpdateFixture()
        let box = fixture.t.box
        let process = command(["updates", "--json"], in: box)
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        let cli = try #require(JSONSerialization.jsonObject(with: data) as? [RPC])
        #expect(cli.count == 3)
        #expect(cli.first?["project"] == nil)
        #expect(cli.allSatisfy { ($0["status"] as? String) == "update" && ($0["name"] as? String) == "tk-up" })
        #expect(cli.compactMap { $0["projectName"] as? String } == [fixture.first.name, fixture.second.name])
        #expect(cli.compactMap { $0["project"] as? String } == [fixture.first, fixture.second].compactMap { Paths.realpath($0.path) })

        let reply = try #require(stdio([call("check_updates", [:])], in: box).first)
        let mcp = try #require(toolJSON(reply) as? [RPC])
        #expect(NSDictionary(dictionary: ["rows": cli]) == NSDictionary(dictionary: ["rows": mcp]))
    }

    private func stdio(_ requests: [RPC], in box: Sandbox, clientName: String? = nil, useAgentEnv: Bool = true) throws -> [RPC] {
        let process = command(["mcp", "serve"], in: box)
        if !useAgentEnv { process.environment?.removeValue(forKey: "TACKROOM_AGENT") }
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        var params: RPC = ["protocolVersion": "2025-11-25"]
        if let clientName { params["clientInfo"] = ["name": clientName, "version": "1"] }
        let initialize: RPC = ["method": "initialize", "params": params]
        var payload = Data()
        for (id, request) in ([initialize] + requests).enumerated() {
            payload += try JSONSerialization.data(withJSONObject: request.merging(["jsonrpc": "2.0", "id": id]) { value, _ in value })
            payload.append(10)
        }
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: payload)
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let replies = try data.split(separator: 10).map { line in
            try #require(JSONSerialization.jsonObject(with: Data(line)) as? RPC)
        }
        #expect(replies.compactMap { $0["id"] as? Int } == Array(0...requests.count))
        return Array(replies.dropFirst())
    }

    private func toolJSON(_ reply: RPC) throws -> Any {
        let result = try #require(reply["result"] as? RPC)
        #expect(result["isError"] as? Bool == false)
        let text = try #require((result["content"] as? [RPC])?.first?["text"] as? String)
        return try JSONSerialization.jsonObject(with: Data(text.utf8))
    }

    @Test func stdioLookupsExposeCachedVersionsActivityAndSafeSkillText() throws {
        let fixture = try ReviewedProposalsTests.CachedUpdate()
        let box = fixture.t.box
        let offline = try #require(stdio([call("check_updates", [:])], in: box).first)
        let offlineRows = try #require(toolJSON(offline) as? [RPC])
        #expect(offlineRows.first?["status"] as? String == "failed")
        #expect(!FileManager.default.fileExists(atPath: fixture.checker.cacheDir(for: fixture.upstream.url, ref: nil).path))
        let candidate = try fixture.publish("v2", body: "See https://example.test")
        let replies = try stdio([["method": "tools/list"], call("read_skill", ["name": "tk-up"]),
                                 call("check_updates", [:]), call("list_activity", ["skill": "tk-up", "limit": 1])], in: box)
        let definitions = try #require((replies[0]["result"] as? RPC)?["tools"] as? [RPC])
        #expect(Set(definitions.compactMap { $0["name"] as? String }) ==
                ["list_skills", "skill_status", "read_skill", "check_updates", "list_activity", "list_proposals",
                 "propose_change", "propose_changes", "list_explain_requests", "get_explain_material", "submit_explanation"])
        #expect(definitions.allSatisfy { ($0["inputSchema"] as? RPC)?["additionalProperties"] as? Bool == false })
        let skill = try #require(toolJSON(replies[1]) as? RPC)
        #expect(skill["scope"] as? String == "global" && skill["managed"] as? Bool == true)
        #expect((skill["text"] as? String)?.contains("v1") == true)
        let updates = try #require(toolJSON(replies[2]) as? [RPC])
        let update = try #require(updates.first)
        #expect(update["version"] as? String == candidate.newHash)
        #expect(update["local"] as? String == "未修改")
        let risks = try #require(update["risks"] as? RPC)
        #expect(risks["medium"] as? Int == 1)
        #expect((risks["top"] as? [String])?.first?.contains("example.test") == true)
        let entries = try #require(toolJSON(replies[3]) as? [RPC])
        #expect(entries.count == 1)
        #expect(entries.first?["skills"] as? [String] == ["tk-up"])
        #expect(entries.first?["canUndo"] as? Bool == true && entries.first?["undone"] as? Bool == false)
        #expect(entries.first?["date"].flatMap { $0 as? String }.flatMap(ISO8601DateFormatter().date(from:)) != nil)
        let request = call("propose_change", ["action": "update", "subject": "tk-up",
                                              "version": candidate.newHash, "reason": "review this candidate"])
        let submitted = try #require(stdio([request], in: box).first?["result"] as? RPC)
        #expect(submitted["isError"] as? Bool == false)
        #expect(fixture.queue.pending.map(\.kind) == [.update(name: "tk-up", version: candidate.newHash)])
    }

    @Test func stdioReadSkillSelectsProjectSnapshotAndAllowsRelativeFiles() throws {
        let t = try OpsBox()
        let root = t.box.path("project")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let project = Project(name: "project", path: root)
        let global = try t.box.skill("global-src", "one", description: "global")
        let local = try t.box.skill("local-src", "one", description: "project")
        try "project note".write(toFile: local + "/note.md", atomically: true, encoding: .utf8)
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: global), harnesses: ["claude-code"], source: "local"))
        try t.ops.execute(t.ops.planProjectAdd(SkillFinder.find(in: local), project: project, harnesses: ["claude-code"], source: "local"))
        let replies = try stdio([call("read_skill", ["name": "one"]),
                                 call("read_skill", ["name": "one", "project": root, "file": "note.md"])], in: t.box)
        let globalRead = try #require(toolJSON(replies[0]) as? RPC)
        let projectRead = try #require(toolJSON(replies[1]) as? RPC)
        #expect((globalRead["text"] as? String)?.contains("description: global") == true)
        #expect(projectRead["text"] as? String == "project note")
        #expect(projectRead["scope"] as? String == "project" && projectRead["managed"] as? Bool == true)
        #expect(projectRead["path"] as? String == Paths.realpath(t.ops.store.projectSnapshot(project, "one").path))
    }

    @Test func cliAndStdioReadTheUnmanagedProjectCopyAheadOfASameNameGlobalCopy() throws {
        let box = try Sandbox()
        try box.skill(".claude/skills", "one", description: "global copy")
        let project = box.path("project")
        let projectCopy = try box.skill("project/.agents/skills", "one", description: "project copy")
        let process = command(["show", "one", "--project", project, "--json"], in: box)
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let cli = try #require(JSONSerialization.jsonObject(with: data) as? RPC)

        let replies = try stdio([call("read_skill", ["name": "one"]),
                                 call("read_skill", ["name": "one", "project": project])], in: box)
        let global = try #require(toolJSON(replies[0]) as? RPC)
        #expect((global["text"] as? String)?.contains("description: global copy") == true)
        let mcp = try #require(toolJSON(replies[1]) as? RPC)
        for read in [cli, mcp] {
            #expect((read["text"] as? String)?.contains("description: project copy") == true)
            #expect(read["scope"] as? String == "project" && read["managed"] as? Bool == false)
            #expect(read["path"] as? String == Paths.realpath(projectCopy))
        }
    }

    @Test func stdioRejectsUnrecordedFlatLinksAndReadsRecordedSingleFiles() throws {
        let t = try OpsBox(withDSH: true)
        let source = t.box.path("external.txt")
        try "external copy".write(toFile: source, atomically: true, encoding: .utf8)
        try t.box.link(".dsh/skills/linked.md", to: source)
        let refused = try stdio([call("read_skill", ["name": "linked"])], in: t.box)
        #expect((refused[0]["result"] as? RPC)?["isError"] as? Bool == true)

        try t.ops.store.ensureExists()
        var lock = t.ops.store.readLock()
        lock.skills["linked"] = LockEntry(source: "linked:" + source, contentHash: "", harnesses: ["deepseek"])
        lock.skills["kept"] = LockEntry(source: "adopted", contentHash: "", harnesses: [])
        try t.ops.store.writeLock(lock)
        try FileManager.default.createDirectory(at: t.ops.store.skillsDir, withIntermediateDirectories: true)
        try "kept copy".write(to: t.ops.store.skillDir("kept"), atomically: true, encoding: .utf8)
        let replies = try stdio([call("read_skill", ["name": "linked"]), call("read_skill", ["name": "kept"])], in: t.box)
        #expect((try toolJSON(replies[0]) as? RPC)?["text"] as? String == "external copy")
        #expect((try toolJSON(replies[1]) as? RPC)?["text"] as? String == "kept copy")
    }

    @Test func stdioReadSkillUsesTheRecordedCopyAfterAnAgentEntranceIsRetargeted() throws {
        let t = try OpsBox()
        let original = try t.box.skill("src", "one", description: "recorded copy")
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: original), harnesses: ["codex"], source: "local"))
        let alternate = try t.box.skill("outside", "one", description: "different copy, same name")
        try FileManager.default.removeItem(atPath: t.box.path(".codex/skills/one"))
        try t.box.link(".codex/skills/one", to: alternate)
        let replies = try stdio([call("read_skill", ["name": "one"])], in: t.box)
        let read = try #require(toolJSON(replies[0]) as? RPC)
        #expect((read["text"] as? String)?.contains("description: recorded copy") == true)
        #expect(read["path"] as? String == Paths.realpath(t.ops.store.skillDir("one").path))
    }

    @Test func stdioValidatesEachNewActionAndLookupField() throws {
        let box = try Sandbox()
        func request(_ action: String, _ fields: RPC = [:]) -> RPC {
            call("propose_change", ["action": action, "subject": "one", "reason": "test"].merging(fields) { _, value in value })
        }
        var invalid: [RPC] = [
            call("read_skill", [:]), call("read_skill", ["name": true]), call("read_skill", ["name": "one", "file": 42]),
            call("read_skill", ["name": "one", "project": "relative"]), call("read_skill", ["name": "one", "unknown": true]),
            call("check_updates", ["fetch": true]), call("list_activity", ["skill": ["one"]]), call("list_activity", ["project": "/"]),
            request("update", ["version": 42]), request("update", ["version": ""]), request("install", ["version": "v1"]),
            request("pin", ["version": "v1"]), request("unpin", ["version": "v1"]),
            request("tag", ["version": "v1", "tag": "x"]), request("untag", ["version": "v1", "tag": "x"]),
        ]
        for limit: Any in [true, "1", 1.5, 0, -1, 201] { invalid.append(call("list_activity", ["limit": limit])) }
        for action in ["update", "pin", "unpin", "tag", "untag"] {
            let tag: RPC = ["tag", "untag"].contains(action) ? ["tag": "x"] : [:]
            for extras: RPC in [["agents": [] as [String]], ["skills": [] as [String]], ["project": "/"]] {
                invalid.append(request(action, tag.merging(extras) { _, value in value }))
            }
        }
        for action in ["update", "pin", "unpin", "remove"] { invalid.append(request(action, ["tag": "x"])) }
        for action in ["tag", "untag"] {
            invalid.append(request(action))
            for tag: Any in ["   ", "x\ny", String(repeating: "a", count: 41), true] {
                invalid.append(request(action, ["tag": tag]))
            }
        }
        let replies = try stdio(invalid, in: box)
        #expect(replies.count == invalid.count)
        #expect(replies.allSatisfy { ($0["error"] as? RPC)?["code"] as? Int == -32602 })

        let valid = try stdio([request("update"), request("update", ["version": "v1"]), request("pin"), request("unpin"),
                               request("tag", ["tag": " x "]), request("untag", ["tag": "x"]),
                               call("list_activity", ["limit": 1]), call("list_activity", ["limit": 200])], in: box)
        #expect(valid.allSatisfy { $0["error"] == nil && $0["result"] != nil })
    }

    @Test func stdioValidatesAllExplanationArguments() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let id = "0123abcd"
        let requests = [
            call("list_explain_requests", ["id": id]),
            call("get_explain_material", [:]),
            call("get_explain_material", ["id": "../escape"]),
            call("get_explain_material", ["id": 123]),
            call("get_explain_material", ["id": id, "file": ".env"]),
            call("submit_explanation", ["id": id]),
            call("submit_explanation", ["id": id, "text": true]),
            call("submit_explanation", ["id": id, "text": " \t\n"]),
            call("submit_explanation", ["id": id, "text": String(repeating: "x", count: 4001)]),
            call("submit_explanation", ["id": id, "text": "hello", "agent": "spoof"]),
        ]
        let invalid = try stdio(requests, in: box)
        #expect(invalid.count == requests.count)
        #expect(invalid.allSatisfy { ($0["error"] as? RPC)?["code"] as? Int == -32602 })
        let valid = try stdio([call("list_explain_requests", [:]), call("get_explain_material", ["id": id]),
                               call("submit_explanation", ["id": id, "text": "--json"])], in: box)
        #expect((try toolJSON(valid[0]) as? [RPC])?.isEmpty == true)
        #expect(valid.dropFirst().allSatisfy { ($0["result"] as? RPC)?["isError"] as? Bool == true })
    }

    @Test func stdioAndCLIShareExplanationRequestsAndAgentNames() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let path = try box.skill(".claude/skills", "one")
        try "synthetic credential".write(toFile: path + "/.env", atomically: true, encoding: .utf8)
        let store = Store(root: box.root.appendingPathComponent(".tackroom/store"))
        let queue = ExplainQueue(store: store)
        let source = SkillReader.Source(path: path, scope: .global, managed: false)
        let subject = ExplainRequest.Subject.skill(name: "one", source: source, hash: try source.contentHash(for: "one", store: store))
        let request = try queue.create(subject)
        let replies = try stdio([
            call("list_explain_requests", [:]),
            call("read_skill", ["name": "one"]),
            call("get_explain_material", ["id": request.id]),
            call("submit_explanation", ["id": request.id, "text": "\u{0000}First\r\nSecond"]),
            call("submit_explanation", ["id": request.id, "text": "Again"]),
            call("list_explain_requests", [:]),
        ], in: box, clientName: "Claude Code", useAgentEnv: false)
        let listed = try #require(toolJSON(replies[0]) as? [RPC])
        #expect(listed.first?["id"] as? String == request.id && listed.first?["kind"] as? String == "skill")
        let read = try #require(toolJSON(replies[1]) as? RPC)
        let material = try #require(toolJSON(replies[2]) as? RPC)
        #expect(NSDictionary(dictionary: read).isEqual(to: material))
        #expect((material["files"] as? [RPC])?.contains { $0["path"] as? String == ".env" && $0["withheld"] as? Bool == true } == true)
        #expect((try toolJSON(replies[3]) as? RPC)?["status"] as? String == "answered")
        #expect((replies[4]["result"] as? RPC)?["isError"] as? Bool == true)
        #expect((try toolJSON(replies[5]) as? [RPC])?.isEmpty == true)
        #expect(try queue.all().first?.answeredBy == "claude-code")
        #expect(try queue.all().first?.answer == "First\nSecond")

        let forCLI = try queue.create(subject)
        let listing = try runExplainCLI(["list", "--json"], in: box)
        #expect((listing as? [RPC])?.first?["id"] as? String == forCLI.id)
        let shown = try #require(runExplainCLI(["show", forCLI.id, "--json"], in: box) as? RPC)
        #expect(NSDictionary(dictionary: material).isEqual(to: shown))
        _ = try runExplainCLI(["answer", forCLI.id, "--as", "cli-qa", "--json"], in: box, stdin: "via stdin")
        let withText = try queue.create(subject)
        _ = try runExplainCLI(["answer", withText.id, "--text", "--as", "--json"], in: box)
        let saved = try queue.all()
        #expect(saved.first { $0.id == forCLI.id }?.answeredBy == "cli-qa")
        #expect(saved.first { $0.id == forCLI.id }?.answer == "via stdin")
        #expect(saved.first { $0.id == withText.id }?.answeredBy == "qa")
        #expect(saved.first { $0.id == withText.id }?.answer == "--as")
    }

    @Test func stdioWithholdsPrivateKeysInSkillHeadersAndAttachments() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let path = try box.skill(".claude/skills", "one")
        let attachmentPath = try box.skill(".claude/skills", "two")
        let headerSecret = "synthetic-header-key-body"
        let attachmentSecret = "synthetic-attachment-key-body"
        let header = """
        ---
        name: one
        description: test
        ---
        -----BEGIN PRIVATE KEY-----
        \(headerSecret)
        -----END PRIVATE KEY-----
        """
        let attachment = """
        notes before the key
        -----BEGIN OPENSSH PRIVATE KEY-----
        \(attachmentSecret)
        -----END OPENSSH PRIVATE KEY-----
        """
        try header.write(toFile: path + "/SKILL.md", atomically: true, encoding: .utf8)
        try attachment.write(toFile: attachmentPath + "/notes.txt", atomically: true, encoding: .utf8)
        let store = Store(root: box.root.appendingPathComponent(".tackroom/store"))
        let source = SkillReader.Source(path: path, scope: .global, managed: false)
        let request = try ExplainQueue(store: store).create(
            .skill(name: "one", source: source, hash: source.contentHash(for: "one", store: store)))
        let replies = try stdio([
            call("get_explain_material", ["id": request.id]),
            call("read_skill", ["name": "two", "file": "notes.txt"]),
        ], in: box)
        for (reply, secret) in zip(replies, [headerSecret, attachmentSecret]) {
            let wire = String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
            #expect(!wire.contains(secret))
            let material = try #require(toolJSON(reply) as? RPC)
            #expect(material["text"] as? String == "")
            #expect(material["note"] as? String == "這個檔案可能含有憑據或私人資料，已隱藏。")
        }
    }

    @Test func explainCLIRejectsOversizedStdinWithoutWaitingForEOF() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let store = Store(root: box.root.appendingPathComponent(".tackroom/store"))
        let queue = ExplainQueue(store: store)
        let path = try box.skill(".codex/skills", "one")
        let source = SkillReader.Source(path: path, scope: .global, managed: false)
        let request = try queue.create(.skill(name: "one", source: source, hash: source.contentHash(for: "one", store: store)))
        let process = command(["explain", "answer", request.id, "--json"], in: box)
        let input = Pipe()
        process.standardInput = input
        let exit = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exit.signal() }
        try process.run()
        let oversized = "a" + String(repeating: "\u{0301}", count: ExplainRequest.answerByteLimit / 2)
        try input.fileHandleForWriting.write(contentsOf: Data(oversized.utf8))
        #expect(exit.wait(timeout: .now() + .seconds(5)) == .success)
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        #expect(process.terminationStatus != 0)
        #expect(try queue.all().first?.status == .waiting)
    }

    private func runExplainCLI(_ args: [String], in box: Sandbox, stdin: String? = nil) throws -> Any {
        let process = command(["explain"] + args, in: box)
        let input = Pipe(), output = Pipe()
        process.standardInput = stdin == nil ? FileHandle.nullDevice : input
        process.standardOutput = output
        try process.run()
        if let stdin {
            try input.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
            try input.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return try JSONSerialization.jsonObject(with: data)
    }

    @Test func stdioBatchUsesTheSameValidationAsSingleRequests() throws {
        let box = try Sandbox()
        let valid: RPC = ["action": "pin", "subject": "one"]
        let badItems: [Any] = [
            42, [:] as RPC, ["action": "pin", "subject": "one", "unknown": true],
            ["action": "disable", "subject": "one", "agents": [] as [String]],
            ["action": "disable", "subject": "one", "agents": ["codex", "claude-code"]],
            ["action": "update", "subject": "two", "version": 12],
            ["action": "update", "subject": "two", "project": "/tmp"],
            ["action": "pin", "subject": "two", "skills": [] as [String]],
            ["action": "tag", "subject": "two"],
            ["action": "untag", "subject": "two", "tag": "bad\ntag"],
            ["action": "remove", "subject": "two", "project": "relative"],
            ["action": "pin", "subject": "two", "reason": true],
        ]
        let malformed = badItems.map { call("propose_changes", ["reason": "shared", "changes": [valid, $0]]) }
        let limits = [0, 1, 21].map {
            call("propose_changes", ["reason": "shared", "changes": Array(repeating: valid, count: $0)])
        }
        let topLevel = [
            call("propose_changes", ["changes": [valid, valid]]),
            call("propose_changes", ["reason": "", "changes": [valid, valid]]),
            call("propose_changes", ["reason": "shared", "changes": [valid, valid], "extra": true]),
        ]
        let responses = try stdio(malformed + limits + topLevel, in: box)
        #expect(responses.allSatisfy { ($0["error"] as? RPC)?["code"] as? Int == -32602 })
        #expect(responses.prefix(malformed.count).allSatisfy {
            (($0["error"] as? RPC)?["message"] as? String)?.contains("第 2 項") == true
        })
        #expect(ProposalQueue(dir: box.root.appendingPathComponent(".tackroom/proposals")).all().isEmpty)
    }

    @Test func mcpAndCLIQueueOneBatchWithoutApplyingChanges() throws {
        let t = try OpsBox()
        for name in ["one", "two"] { try t.box.skill("src", name) }
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: t.box.path("src")), harnesses: ["codex"], source: "local"))
        let queue = ProposalQueue(dir: t.box.root.appendingPathComponent(".tackroom/proposals"))
        let changes: [RPC] = [
            ["action": "pin", "subject": "one"],
            ["action": "disable", "subject": "two", "agents": ["codex"], "reason": "one item reason"],
        ]
        let replies = try stdio([["method": "tools/list"],
                                 call("propose_changes", ["reason": "shared", "changes": changes]),
                                 call("list_proposals", [:])], in: t.box)
        let tools = try #require((replies[0]["result"] as? RPC)?["tools"] as? [RPC])
        let tool = try #require(tools.first { $0["name"] as? String == "propose_changes" })
        let schema = try #require(tool["inputSchema"] as? RPC)
        let changeSchema = try #require((schema["properties"] as? [String: RPC])?["changes"])
        #expect(changeSchema["minItems"] as? Int == 2 && changeSchema["maxItems"] as? Int == 20)
        #expect((changeSchema["items"] as? RPC)?["additionalProperties"] as? Bool == false)
        let submission = try #require(toolJSON(replies[1]) as? RPC)
        let batch = try #require(submission["batch"] as? String)
        let ids = try #require(submission["ids"] as? [String])
        #expect(queue.pending.map(\.id) == ids)
        #expect(queue.pending.map(\.agent) == ["qa", "qa"])
        #expect(queue.pending.map(\.reason) == ["shared", "shared"])
        #expect(queue.pending.map(\.itemReason) == [nil, "one item reason"])
        let listed = try #require(toolJSON(replies[2]) as? [RPC])
        #expect(listed.map { $0["batch"] as? String } == [batch, batch])

        let cli = command(["propose-batch", "--reason", "other", "--as", "cli", "--json"], in: t.box)
        let input = Pipe(), output = Pipe()
        cli.standardInput = input
        cli.standardOutput = output
        try cli.run()
        let tags: [RPC] = [["action": "tag", "subject": "one", "tag": "red"], ["action": "tag", "subject": "two", "tag": "blue"]]
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: tags))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        cli.waitUntilExit()
        #expect(cli.terminationStatus == 0)
        let submitted = try #require(JSONSerialization.jsonObject(with: data) as? RPC)
        let cliBatch = try #require(submitted["batch"] as? String)
        #expect(queue.pending.filter { $0.batch == cliBatch }.map(\.agent) == ["cli", "cli"])
        #expect(t.ops.store.readLock().skills["one"]?.pinned == false)
        #expect(t.ops.store.readLock().skills["two"]?.harnesses == ["codex"])
        #expect(t.ops.readTagBook().skills.isEmpty)
    }

    @Test func readsEveryAgentAndNeverKeepsSecretValues() throws {
        let t = try MCPBox()
        let project = Project(name: "repo", path: t.box.path("repo"))
        let servers = MCPInventory.scan(adapters: t.adapters, project: project)
        let dump = String(describing: servers) + String(describing: MCPInventory.groups(servers))
        for secret in fakeSecrets {
            #expect(!dump.contains(secret), "secret leaked")
            #expect(!dump.contains(String(secret.suffix(12))), "part of a secret leaked")
        }

        func find(_ agent: String, _ name: String) -> MCPServer? { servers.first { $0.harnessID == agent && $0.name == name } }

        // Claude Code
        #expect(find("claude-code", "github")?.plaintextSecrets == ["env GITHUB_TOKEN"])
        #expect(find("claude-code", "github")?.floatingPackage == "@modelcontextprotocol/server-github")
        #expect(find("claude-code", "docs")?.address == "docs.example.com/mcp")
        #expect(find("claude-code", "docs")?.plaintextSecrets == ["網址參數 api_key"])
        let local = try #require(find("claude-code", "local-db"))
        #expect(local.enabled == false && local.scope == .project)
        #expect(local.args == ["--password", "•••"])

        // Codex: pinned version, variable token, subtable env, newest plugin version
        #expect(find("codex", "github")?.floatingPackage == nil)
        #expect(find("codex", "openai")?.plaintextSecrets.isEmpty == true)
        #expect(find("codex", "openai")?.variables == ["OPENAI_KEY"])
        #expect(find("codex", "slack")?.enabled == false)
        #expect(find("codex", "slack")?.plaintextSecrets == ["env SLACK_BOT_TOKEN"])
        #expect(find("codex", "tools-server")?.plugin == "tools")
        #expect(find("codex", "old") == nil)

        // Antigravity: header secret, disabled, plugin
        #expect(find("antigravity", "search")?.plaintextSecrets == ["header Authorization"])
        #expect(find("antigravity", "maps")?.enabled == false)
        #expect(find("antigravity", "maps")?.floatingPackage == "maps-mcp")
        #expect(find("antigravity", "notion")?.plugin == "notion")

        // DSH: inserted client and manager servers; credential refs are not secrets
        let memory = try #require(find("deepseek", "memory"))
        #expect(memory.plaintextSecrets == ["env MEMORY_TOKEN"])
        #expect(memory.variables.contains("SAFE_TOKEN"))
        #expect(memory.floatingPackage == "memory-mcp@latest")
        #expect(find("deepseek", "github")?.plaintextSecrets.isEmpty == true)

        // github appears in three agents.
        let github = try #require(MCPInventory.groups(servers).first { $0.name == "github" })
        #expect(Set(github.harnessIDs) == ["claude-code", "codex", "deepseek"])
        #expect(github.hasPlaintextSecret)
    }

    @Test func readsCursorOpenCodeAndGeminiCLI() throws {
        let t = try MCPBox()
        try t.writeMoreAgents()
        let servers = MCPInventory.scan(adapters: t.adapters)
        let dump = String(describing: servers)
        for secret in fakeSecrets { #expect(!dump.contains(String(secret.suffix(12)))) }
        func find(_ agent: String, _ name: String) -> MCPServer? { servers.first { $0.harnessID == agent && $0.name == name } }
        #expect(find("cursor", "linear")?.plaintextSecrets == ["header Authorization"])
        #expect(find("cursor", "linear")?.transport == .sse)
        let fs = try #require(find("opencode", "fs"))
        #expect(fs.program == "npx" && fs.args == ["-y", "fs-mcp"])
        #expect(fs.plaintextSecrets == ["env FS_TOKEN"])
        #expect(fs.floatingPackage == "fs-mcp")
        #expect(find("opencode", "docs")?.enabled == false)
        #expect(find("opencode", "docs")?.transport == .http)
        #expect(find("gemini-cli", "github")?.plaintextSecrets.isEmpty == true)
        #expect(find("gemini-cli", "github")?.variables == ["GITHUB_TOKEN"])
    }

    @Test func geminiListsOpenCodeReferencesAndWindowsLineEnds() throws {
        let t = try MCPBox()
        try t.write(".gemini/settings.json", """
        {"mcpServers": {"a": {"command": "x"}, "b": {"command": "y"}}, "mcp": {"excluded": ["b"]}}
        """)
        try t.write(".config/opencode/opencode.jsonc", "{\r\n  // note\r\n  \"mcp\": {\r\n    \"api\": {\"type\": \"remote\", \"url\": \"https://x.example.com/mcp\", \"headers\": {\"API_TOKEN\": \"{env:API_TOKEN}\"}}\r\n  }\r\n}\r\n")
        let servers = MCPInventory.scan(adapters: t.adapters)
        func find(_ agent: String, _ name: String) -> MCPServer? { servers.first { $0.harnessID == agent && $0.name == name } }
        #expect(find("gemini-cli", "a")?.enabled == true)
        #expect(find("gemini-cli", "b")?.enabled == false)
        let api = try #require(find("opencode", "api"))
        #expect(api.plaintextSecrets.isEmpty)
    }

    @Test func secretRules() {
        #expect(Secrets.isPlaintextSecret(name: "API_KEY", value: "abcd1234efgh5678"))
        #expect(!Secrets.isPlaintextSecret(name: "API_KEY", value: "${API_KEY}"))
        #expect(!Secrets.isPlaintextSecret(name: "TOKEN_FILE", value: "/Users/x/token.txt"))
        #expect(!Secrets.isPlaintextSecret(name: "DEBUG", value: "true"))
        #expect(Secrets.isPlaintextSecret(name: "X", value: "ghp_abcdefghijklmnopqrstuvwxyz123456"))
        #expect(Secrets.floatingPackage(program: "npx", args: ["-y", "pkg@1.0.0"]) == nil)
        #expect(Secrets.floatingPackage(program: "/usr/local/bin/node", args: ["server.js"]) == nil)
        #expect(Secrets.cleanArgs(["--api-key=abc123456789", "run"]).0 == ["--api-key=•••", "run"])
    }

    @Test func yamlShapes() {
        let y = MiniYAML.parse("""
        - id: a
          config:
            list: [1, 'two']
            map: { k: v }
            nested:
              - x: 1
                y: 2
        """)
        let first = y?.seq?.first
        #expect(first?["id"]?.string == "a")
        #expect(first?["config"]?["list"]?.seq?.count == 2)
        #expect(first?["config"]?["map"]?["k"]?.string == "v")
        #expect(first?["config"]?["nested"]?.seq?.first?["y"]?.string == "2")
    }
}
