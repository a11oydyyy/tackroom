import Foundation
import TackroomKit

extension AppModel {
    var mcpAdapters: [HarnessAdapter] {
        let installed = Set(installedAdapters.map(\.id))
        return visibleAdapters.filter { installed.contains($0.id) || MCPWriteAgent(rawValue: $0.id) != nil }
    }

    @discardableResult
    func previewMCP(name: String, wishes: [String: MCPWish], servers: [MCPServer] = [], draft: MCPDraft? = nil) -> Task<Void, Never>? {
        guard let request = claimPreview() else { return nil }
        let targets: [MCPWriteAgent: MCPWish] = Dictionary(uniqueKeysWithValues: wishes.compactMap { id, wish in
            guard agentVisibility[id] != false else { return nil }
            return MCPWriteAgent(rawValue: id).map { ($0, wish) }
        })
        let ops = operations, place = progress.takePressed()
        return Task {
            let review = await tracked(L("正在讀取 MCP 設定…"), at: place, quiet: true) {
                ops.planMCP(name: name, wishes: targets, servers: servers, draft: draft)
            }.value
            if let place { progress.endWithoutCheck(at: place) }
            guard finishPreview(request) else { return }
            let plan = review.plan.made(with: ops)
            proposal = plan
            mcpInputs = review.launches
        }
    }

    func refreshMCPLauncher() {
        let bundled = Bundle.main.url(forResource: "tackroom", withExtension: nil)
        let sibling = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("tackroom")
        guard let executable = bundled ?? sibling, FileManager.default.isExecutableFile(atPath: executable.path) else { return }
        // A failed copy is surfaced when a plan needs the launcher.
        try? MCPLauncher.refresh(from: executable, home: home)
    }
}
