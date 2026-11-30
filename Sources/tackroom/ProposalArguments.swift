import Foundation
import TackroomKit

enum ProposalArgumentError: LocalizedError {
    case usage

    var errorDescription: String? { L("請求的動作或參數無效。") }
}

enum ProposalAction: String, CaseIterable {
    case install, adopt, enable, disable, remove, update, pin, unpin, tag, untag

    var isToggle: Bool { self == .enable || self == .disable }
    var isTagEdit: Bool { self == .tag || self == .untag }

    var isGlobalSetting: Bool {
        switch self {
        case .update, .pin, .unpin, .tag, .untag: true
        default: false
        }
    }

    func accepts(_ field: String) -> Bool {
        switch field {
        case "agents": self == .install || isToggle
        case "skills": self == .install
        case "project": self == .install || self == .remove
        case "version": self == .update
        case "tag": isTagEdit
        default: false
        }
    }
}

func proposalKind(action: String, subject: String, targets: [String], skills: [String],
                  projectPath: String?, version: String?, tag: String?) throws -> Proposal.Kind {
    let known = Set((DefaultAdapters.all + AdapterConfig.load()).map(\.id))
    for target in targets where !known.contains(target) {
        throw TackroomError.invalid(L("不認得 agent「\(target)」；可用：\(known.sorted().joined(separator: L("、")))"))
    }
    guard let action = ProposalAction(rawValue: action) else { throw ProposalArgumentError.usage }
    if action.isGlobalSetting {
        guard projectPath == nil else {
            if action == .update { throw TackroomError.invalid(L("propose update 目前只支援全域 skill。")) }
            throw TackroomError.invalid(L("這個請求只支援全域 skill。"))
        }
        guard targets.isEmpty, skills.isEmpty else { throw ProposalArgumentError.usage }
    }
    switch action {
    case .install:
        let requested = targets.isEmpty ? ["claude-code", "codex"] : targets
        let source = Paths.realpath(subject) ?? subject
        return .install(source: source, skills: skills, agents: requested, projectPath: projectPath)
    case .enable, .disable:
        guard projectPath == nil else {
            throw TackroomError.invalid(L("enable 和 disable 只支援全域 skill，無法用 --project 切換專案副本。"))
        }
        guard targets.count == 1, skills.isEmpty else { throw ProposalArgumentError.usage }
        return .toggle(name: subject, agent: targets[0], on: action == .enable)
    case .remove:
        guard targets.isEmpty, skills.isEmpty else { throw ProposalArgumentError.usage }
        return projectPath.map { .projectRemove(name: subject, path: $0) } ?? .remove(name: subject)
    case .adopt:
        guard projectPath == nil else {
            throw TackroomError.invalid(L("adopt 只支援全域 skill，無法用 --project 收編專案副本。"))
        }
        guard targets.isEmpty, skills.isEmpty else { throw ProposalArgumentError.usage }
        return .adopt(name: subject, explicitlyGlobal: true)
    case .update:
        guard version.map({ !$0.isEmpty && !$0.hasPrefix("--") }) != false else { throw ProposalArgumentError.usage }
        return .update(name: subject, version: version ?? "")
    case .pin, .unpin:
        return .pin(name: subject, pinned: action == .pin)
    case .tag, .untag:
        guard let tag else { throw TackroomError.invalid(L("請用 --tag 指定標籤。")) }
        return .tag(name: subject, tag: tag, on: action == .tag)
    }
}
