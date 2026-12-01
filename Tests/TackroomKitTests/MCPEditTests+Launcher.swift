import Foundation
import Testing
@testable import TackroomKit

extension MCPEditTests {
    @Test func claudeLocatorAndStdinUseTheStandInHome() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let path = box.home.appendingPathComponent(".local/bin/claude")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        #!/bin/sh
        [ "$HOME" = "$CLAUDE_CONFIG_DIR" ] || exit 11
        if [ "$*" = "mcp add-json --help" ]; then
            echo 'Use - to read JSON from stdin.'
            exit 0
        fi
        [ "$1 $2 $3 $4 $5 $6" = "mcp add-json -s user test -" ] || exit 12
        [ -z "${ANTHROPIC_API_KEY:-}" ] || exit 13
        /bin/cat > "$HOME/stdin.json"
        """.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        let cli = LocalClaudeMCPCLI(home: box.home, environment: [
            "PATH": "/usr/bin:/bin", "TACKROOM_HOME": box.home.path,
            "HOME": "/wrong", "CLAUDE_CONFIG_DIR": "/wrong", "ANTHROPIC_API_KEY": "fixture-only"
        ])
        #expect(cli.executable == path.path)
        #expect(cli.environment["HOME"] == box.home.path)
        #expect(cli.environment["CLAUDE_CONFIG_DIR"] == box.home.path)
        let data = Data(#"{"type":"stdio","command":"echo"}"#.utf8)
        try cli.add("test", json: data)
        #expect(try Data(contentsOf: box.home.appendingPathComponent("stdin.json")) == data)
    }

    @Test func secretLaunchPinsExecutableAndFiltersInheritedInjectionVariables() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let bin = box.home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let command = bin.appendingPathComponent("g1-mcp-test")
        try "#!/bin/sh\nexit 0\n".write(to: command, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
        let draft = try MCPDraft.parse(#"{"command":"g1-mcp-test","env":{"API_KEY":"fixture-only","FOO":"reviewed"}}"#)
        let review = box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: draft)
        let id = try #require(review.launches.keys.first)
        let item = try #require(review.launches[id])
        #expect(item.command == command.path)
        #expect(item.searchPath == [bin.path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            .joined(separator: ":"))
        let allowed = ["HOME": box.home.path, "USER": "some-user", "LOGNAME": "some-user", "SHELL": "/bin/sh", "TMPDIR": "/tmp",
                       "LANG": "C", "LC_ALL": "C", "LC_CTYPE": "C", "TERM": "dumb", "TZ": "UTC", "__CF_USER_TEXT_ENCODING": "0",
                       "HTTP_PROXY": "proxy", "HTTPS_PROXY": "proxy", "NO_PROXY": "localhost", "ALL_PROXY": "proxy",
                       "http_proxy": "proxy", "https_proxy": "proxy", "no_proxy": "localhost", "all_proxy": "proxy"]
        var inherited = allowed
        inherited.merge(["PATH": "/untrusted/bin", "FOO": "unreviewed", "API_KEY": "inherit"]) { _, value in value }
        let injection = ["JAVA_TOOL_OPTIONS", "UNREVIEWED_FOO", "DYLD_INSERT_LIBRARIES", "DYLD_CUSTOM", "LD_PRELOAD", "LD_LIBRARY_PATH", "NODE_OPTIONS", "NODE_PATH",
                         "PYTHONPATH", "PYTHONSTARTUP", "PYTHONHOME", "RUBYOPT", "RUBYLIB", "PERL5OPT", "PERL5LIB", "BASH_ENV", "ENV"]
        for key in injection { inherited[key] = "fixture" }
        let environment = try MCPLauncher.launchEnvironment(item, inherited: inherited)
        #expect(environment["PATH"] == item.searchPath)
        #expect(allowed.allSatisfy { environment[$0.key] == $0.value })
        #expect(environment["API_KEY"] == "fixture-only")
        #expect(environment["FOO"] == "reviewed")
        #expect(injection.allSatisfy { environment[$0] == nil })
        let unreviewed = MCPLaunch(command: item.command, args: [], env: [:], searchPath: item.searchPath)
        #expect(try MCPLauncher.launchEnvironment(unreviewed, inherited: inherited)["FOO"] == nil)

        try box.apply(review)
        #expect(box.secrets.get(id)?.command == command.path)
        try FileManager.default.removeItem(at: command)
        let next = box.ops.planMCP(name: "missing", wishes: [.codex: .add], draft: draft)
        #expect(next.plan.blocker == MCPWriteIssue.missingExecutable("g1-mcp-test").localizedDescription)
        #expect(next.plan.steps.isEmpty)

        #expect(throws: MCPWriteIssue.legacyLaunch) {
            try MCPLauncher.launchEnvironment(MCPLaunch(command: "g1-mcp-test", args: [], env: [:]), inherited: inherited)
        }
    }

    @Test func oldClaudeProbeBlocksRemoveAndRerunsWhenBinaryChanges() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        try box.write(.claude, #"{"mcpServers":{"test":{"command":"echo"}}}"#)
        let path = box.home.appendingPathComponent(".local/bin/claude")
        let probes = box.home.appendingPathComponent("probe-log")
        let writes = box.home.appendingPathComponent("write-log")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        func install(_ help: String) throws {
            try """
            #!/bin/sh
            if [ "$*" = "mcp add-json --help" ]; then
                echo hit >> "$HOME/probe-log"
                echo '\(help)'
                exit 0
            fi
            echo called >> "$HOME/write-log"
            """.write(to: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        }
        try install("Usage: claude mcp add-json [options] <name> <json>")
        let cli = LocalClaudeMCPCLI(home: box.home, environment: ["PATH": "/usr/bin:/bin", "TACKROOM_HOME": box.home.path])
        let ops = Operations(store: box.ops.store, adapters: box.adapters, home: box.home,
                             mcpSecrets: box.secrets, claudeMCP: cli)
        let server = try #require(box.servers("test").first)
        let blocker = MCPWriteIssue.oldClaude.localizedDescription
        #expect(ops.mcpBlocker(agent: .claude, name: "test", switching: server) == blocker)
        #expect(ops.planMCP(name: "test", wishes: [.claude: .off], servers: [server]).plan.blocker == blocker)
        #expect(throws: MCPWriteIssue.oldClaude) { try cli.remove("test") }
        #expect(!FileManager.default.fileExists(atPath: writes.path))
        #expect(try String(contentsOf: probes, encoding: .utf8) == "hit\n")

        try install("Pass '-' in place of JSON to read from stdin")
        try cli.checkWriteSupport()
        #expect(try String(contentsOf: probes, encoding: .utf8) == "hit\nhit\n")
    }

    @Test(arguments: ["server.py", ".py", "subdir/file", "./script", "../escape", "script.JS", "app.jar", "--src=folder/main"])
    func relativeScriptArgumentsAreBlockedBeforePlanAndAtLaunch(_ argument: String) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let env = ["API_KEY": "fixture-secret"]
        let json = try MCPDefinition.jsonData(["command": "/usr/bin/true", "args": [argument], "env": env])
        let draft = try MCPDraft.parse(String(decoding: json, as: UTF8.self))
        let blocker = MCPWriteIssue.relativeKeyedArgument.localizedDescription
        #expect(box.ops.mcpBlocker(agent: .codex, name: "test", draft: draft) == blocker)
        let review = box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: draft)
        #expect(review.plan.blocker == blocker)
        #expect(review.plan.steps.isEmpty && review.launches.isEmpty)

        let stored = MCPLaunch(command: "/usr/bin/true", args: [argument], env: env, searchPath: "/usr/bin:/bin")
        #expect(throws: MCPWriteIssue.relativeKeyedArgument) { try MCPLauncher.launchEnvironment(stored, inherited: [:]) }

        let absolute = MCPLaunch(command: "/usr/bin/true", args: ["/tmp/server.py"], env: env, searchPath: "/usr/bin:/bin")
        for allowed in ["@notionhq/notion-mcp-server", "@scope/pkg@1.2.3", "-y", "--port=8080", "https://example.com/mcp"] {
            let ok = MCPLaunch(command: "/usr/bin/true", args: [allowed], env: env, searchPath: "/usr/bin:/bin")
            #expect(try MCPLauncher.launchEnvironment(ok, inherited: [:])["API_KEY"] == "fixture-secret")
        }
        #expect(try MCPLauncher.launchEnvironment(absolute, inherited: [:])["API_KEY"] == "fixture-secret")
        let plain = try MCPDraft.parse(#"{"command":"/usr/bin/true","args":["server.py"]}"#)
        #expect(box.ops.planMCP(name: "plain", wishes: [.codex: .add], draft: plain).plan.blocker == nil)
    }

    @Test(arguments: ["DYLD_INSERT_LIBRARIES", "LD_CUSTOM", "NODE_OPTIONS", "NODE_PATH", "PYTHONPATH", "PYTHONSTARTUP", "PYTHONHOME",
                      "RUBYOPT", "RUBYLIB", "PERL5OPT", "PERL5LIB", "BASH_ENV", "ENV",
                      "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS", "CLASSPATH"])
    func reviewedLoaderOptionsAreBlockedBeforePlanAndAtLaunch(_ name: String) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let env = ["API_KEY": "fixture-secret", name: "fixture-only"]
        let json = try MCPDefinition.jsonData(["command": "/usr/bin/true", "env": env])
        let draft = try MCPDraft.parse(String(decoding: json, as: UTF8.self))
        let issue = MCPWriteIssue.keyedLoaderOption(name)
        #expect(box.ops.mcpBlocker(agent: .codex, name: "test", draft: draft) == issue.localizedDescription)
        let review = box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: draft)
        #expect(review.plan.blocker == issue.localizedDescription)
        #expect(review.plan.steps.isEmpty && review.launches.isEmpty)

        let stored = MCPLaunch(command: "/usr/bin/true", args: [], env: env, searchPath: "/usr/bin:/bin")
        #expect(throws: issue) { try MCPLauncher.launchEnvironment(stored, inherited: [:]) }
    }

    @Test func fileKeychainAndCLIExecUseOnlyIDAndSendEnvironment() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let configured = ProcessInfo.processInfo.environment["TACKROOM_G1_CLI"]
        let binary = configured.map { URL(fileURLWithPath: $0) } ?? repo.appendingPathComponent(".build/debug/tackroom")
        try #require(FileManager.default.isExecutableFile(atPath: binary.path), "Build the tackroom CLI before this integration test.")
        try MCPLauncher.refresh(from: binary, home: box.home)
        let launcher = MCPLauncher.url(home: box.home)
        let store = KeychainSecretStore(home: box.home, isolated: true)
        let id = UUID().uuidString.lowercased()
        let item = try MCPLauncher.pin(MCPLaunch(command: "env", args: [], env: ["TACKROOM_CANARY": canary]), home: box.home)
        let attacker = box.home.appendingPathComponent("other-bin")
        try FileManager.default.createDirectory(at: attacker, withIntermediateDirectories: true)
        let shadow = attacker.appendingPathComponent("env")
        try "#!/bin/sh\nexit 19\n".write(to: shadow, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shadow.path)
        try store.put(id, item)
        let matches = try store.get(id) == item
        #expect(matches)
        #expect(FileManager.default.fileExists(atPath: box.home.appendingPathComponent(".tackroom/mcp-test.keychain-db").path))

        func run(_ arguments: [String]) throws -> (Int32, Data, String) {
            let process = Process()
            process.executableURL = launcher
            process.arguments = arguments
            process.currentDirectoryURL = attacker
            process.environment = ["HOME": attacker.path, "TACKROOM_HOME": box.home.path, "CFFIXED_USER_HOME": attacker.path,
                                   "TMPDIR": attacker.path, "PATH": attacker.path, "TACKROOM_CANARY": "inherited", "KEEP_ME": "yes",
                                   "NODE_OPTIONS": "fixture", "BASH_ENV": "fixture",
                                   "JAVA_TOOL_OPTIONS": "fixture", "FOO": "unreviewed", "TZ": "UTC"]
            let stdout = Pipe(), stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr
            let finished = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in finished.signal() }
            try process.run()
            if finished.wait(timeout: .now() + 4) == .timedOut {
                process.terminate()
                throw MCPWriteIssue.launcher
            }
            return (process.terminationStatus, stdout.fileHandleForReading.readDataToEndOfFile(),
                    String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        let result = try run(["mcp", "run", id])
        let found = result.1.range(of: Data(("TACKROOM_CANARY=" + canary).utf8)) != nil
        #expect(result.0 == 0)
        #expect(found)
        #expect(result.1.range(of: Data("TZ=UTC".utf8)) != nil)
        for args in [["mcp", "run", UUID().uuidString.lowercased()], ["mcp", "run", id, "--json"]] {
            let failed = try run(args)
            #expect(failed.0 != 0)
            #expect(failed.1.isEmpty)
            #expect(failed.2.split(separator: "\n").count == 1)
        }
        let printed = String(decoding: result.1, as: UTF8.self)
        let hasFixedPath = printed.split(separator: "\n").contains("PATH=" + (item.searchPath ?? ""))
        let hasInjection = ["NODE_OPTIONS=", "BASH_ENV=", "JAVA_TOOL_OPTIONS=", "FOO=", "KEEP_ME="].contains {
            printed.contains($0)
        }
        #expect(hasFixedPath)
        #expect(!hasInjection)
        try store.deleteTestItem(id)
        #expect(try store.get(id) == nil)

        let pwd = try MCPLauncher.pin(MCPLaunch(command: "/bin/pwd", args: ["-P"], env: ["TACKROOM_CANARY": canary]), home: box.home)
        try store.put(id, pwd)
        let directory = try run(["mcp", "run", id])
        #expect(directory.0 == 0)
        #expect(String(decoding: directory.1, as: UTF8.self).trimmingCharacters(in: .newlines) == Paths.resolveAllowingMissing(box.home).path)
        try store.deleteTestItem(id)

        let script = attacker.appendingPathComponent("isolation-check.sh")
        try #"""
        [ "$HOME" = "$CFFIXED_USER_HOME" ] || exit 9
        printf '%s\n' "$TMPDIR" > "$HOME/mcp-home-marker"
        : > "$TMPDIR/mcp-temp-marker"
        """#.write(to: script, atomically: true, encoding: .utf8)
        let reviewed = ["HOME": attacker.path, "CFFIXED_USER_HOME": attacker.path, "TMPDIR": attacker.path]
        let probe = try MCPLauncher.pin(MCPLaunch(command: "/bin/sh", args: [script.path], env: reviewed), home: box.home)
        try store.put(id, probe)
        let isolated = try run(["mcp", "run", id])
        #expect(isolated.0 == 0)
        #expect(!FileManager.default.fileExists(atPath: attacker.appendingPathComponent("mcp-home-marker").path))
        let marker = box.home.appendingPathComponent("mcp-home-marker")
        let tempPath = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .newlines)
        let temp = URL(fileURLWithPath: tempPath)
        #expect(Paths.resolveAllowingMissing(temp.deletingLastPathComponent()) == Paths.resolveAllowingMissing(box.home))
        #expect(FileManager.default.fileExists(atPath: temp.appendingPathComponent("mcp-temp-marker").path))
        let mode = try FileManager.default.attributesOfItem(atPath: temp.path)[.posixPermissions] as? NSNumber
        #expect(mode?.uint16Value == 0o700)
        try store.deleteTestItem(id)

        try store.put(id, MCPLaunch(command: "env", args: [], env: [:]))
        let legacy = try run(["mcp", "run", id])
        #expect(legacy.0 != 0)
        #expect(legacy.1.isEmpty)
        #expect(legacy.2.contains(MCPWriteIssue.legacyLaunch.localizedDescription))
        try store.deleteTestItem(id)
    }
}
