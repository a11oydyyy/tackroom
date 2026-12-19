import Foundation
import Darwin

// MARK: - Plan

/// One file-system step. Every step is safe to run twice, so a plan that was
/// cut off halfway can simply be run again from where it stopped.
public enum Step: Codable, Sendable, Hashable {
    case copyDir(from: String, to: String)
    case publishUpdate(from: String, to: String, previous: String?, reviewed: String)
    case renamePreferences(from: String, to: String)
    case createFromGit(commit: String, path: String)
    case createCopy(from: String, to: String)
    case ensureFlatDocument(folder: String, target: String)
    case verifyProjectRoot(project: String, expected: String, identity: String? = nil, gitDirectory: String? = nil)
    case projectScope(ProjectScopeChange)
    case verifyEntry(path: String, link: String?)
    case unlinkMatching(path: String, link: String)
    case trash(String)
    case trashPath(path: String, fingerprint: String?)
    case trashReviewed(name: String, entry: LockEntry, fingerprint: String?)
    case stageForCaseRename(name: String, entry: LockEntry, fingerprint: String?, to: String)
    case link(at: String, to: String)
    case unlink(String)
    case restoreFromGit(commit: String, path: String)
    case writeLock(Lockfile)
    /// Writes only the skills this plan changed (base → new) onto the
    /// lockfile as it is when the step runs, so a plan prepared earlier
    /// can't undo another change made in the meantime.
    case patchLock(base: Lockfile, new: Lockfile, project: Project? = nil)
    /// Marks a store path to record in the next commit (files the plan
    /// keeps rather than writes, such as edits made outside Tackroom).
    case include(String)
    case writeFile(path: String, contents: String)
    case replaceText(path: String, expected: String?, main: String, mainText: String, text: String)
    /// Stops the plan if the files changed since the user reviewed them.
    case verifyHash(path: String, hash: String)
    case verifyUpdateSource(path: String, fingerprint: String)
    /// Stops the plan if the installed files changed after the review, so
    /// edits made in the meantime are never overwritten.
    case verifyLocal(path: String, hash: String)
    case editProposalTag(ProposalTagEdit)
    case commit(String)
    case verifyMCPSecrets([MCPSecretReference])
    case applyMCP(MCPChange)
    /// Legacy persisted step. Launcher IDs may be referenced by project configurations.
    case cleanMCPSecrets([String])
    /// Stops the plan unless nothing exists at this path (a link target that was gone at preview).
    case verifyGone(String)
    /// Stops the plan unless this switch is still as the preview saw it (an
    /// entry put back for a skill turned off meanwhile would load it again; a
    /// stray one cleared for a skill turned on meanwhile would cut it off).
    case verifySwitch(name: String, harness: String, on: Bool)
    case verifyInstallation(name: String, id: String?, recordedIn: String)
    case verifyRemovedInstallation(name: String, project: Project?)
    case verifyRemovalFingerprint(path: String, fingerprint: String?)
    /// Stops the plan unless a text file still reads as previewed (nil: still absent).
    case verifyText(path: String, text: String?)
    /// Written by an earlier build into unfinished plans; read as `verifySwitch(on: true)`.
    case verifyEnabled(name: String, harness: String)
    /// Stops the plan if a folder's contents changed since the preview.
    case verifyUnchanged(path: String, hash: String)
    /// Stops the plan unless the entry is still a real folder or file, not a
    /// link (a link to the same content passes `verifyUnchanged`).
    case verifyNotLink(String)
    /// A commit recorded under its own Activity entry (one plan doing several things).
    case commitAs(title: String, op: JournalOp)
}

public extension Plan {
    internal var accessProject: Project? { undoProject ?? op.project }

    func withProjectAccess<T>(_ work: () throws -> T) throws -> T {
        guard let project = accessProject else { return try work() }
        // An old journal has only the bookmark and its original path. A stale
        // bookmark can resolve to a replacement directory at that same path.
        return try project.withResolvedAccess(allowStaleBookmark: projectBinding != nil) { current in
            let expected = projectBinding?.path ?? project.path
            guard current.path == expected,
                  projectBinding.map({ $0.matches(current.path) }) ?? true else {
                throw TackroomError.conflict(L("專案位置在預覽後已有變更，請重新檢視再確認。"))
            }
            return try work()
        }
    }

    /// This plan, marked with the folder settings `ops` uses.
    func made(with ops: Operations) -> Plan {
        var p = self
        p.adaptersKey = ops.adaptersKey
        return p
    }
}

public extension Operations {
    /// The plan and the current on-disk settings must both match this writer's folders.
    func planUsesOldFolders(_ plan: Plan) -> Bool {
        let configured = Paths.$scopedHome.withValue(home) { AdapterConfig.load() }
        return configured != adapters || plan.adaptersKey.map { $0 != adaptersKey } == true
    }

    static var agentFoldersChangedMessage: String {
        L("Agent 的資料夾在這項變更之後改過了，請重新檢視再確認。")
    }

    /// Identifies the agents and folders these operations work with.
    var adaptersKey: Int {
        var h = Hasher()
        h.combine(adapters)
        return h.finalize()
    }
}

public extension Step {
    /// Paths on disk this step writes, moves or removes (store paths included).
    var writtenPaths: [String] {
        switch self {
        case .copyDir(_, let to), .createCopy(_, let to), .publishUpdate(_, let to, _, _), .renamePreferences(_, let to): return [to]
        case .createFromGit(_, let path), .restoreFromGit(_, let path), .writeFile(let path, _),
             .replaceText(let path, _, _, _, _): return [path]
        case .ensureFlatDocument(let folder, _): return [folder]
        case .unlinkMatching(let path, _), .trash(let path), .trashPath(let path, _), .unlink(let path): return [path]
        case .link(let at, _): return [at]
        case .projectScope(let change): return [change.target]
        case .stageForCaseRename(_, _, _, let to): return [to]
        case .applyMCP(let change): return [change.file]
        case .verifyMCPSecrets, .cleanMCPSecrets: return []
        case .trashReviewed, .verifyProjectRoot, .verifyEntry, .writeLock, .patchLock, .include, .verifyHash, .verifyUpdateSource,
             .verifyLocal, .editProposalTag, .commit, .verifyGone, .verifySwitch, .verifyInstallation, .verifyRemovedInstallation,
             .verifyRemovalFingerprint, .verifyEnabled, .verifyText, .verifyUnchanged, .verifyNotLink, .commitAs:
            return []
        }
    }
}

/// A line in the preview the user approves before anything is written.
public struct PreviewLine: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case add, remove, change, keep, warning }
    public var id: String { kind.rawValue + text }
    public var kind: Kind
    public var text: String

    /// 安裝預覽可摺疊的例行新增。舊紀錄和其他操作保留完整顯示。
    public enum InstallDetail: Codable, Hashable, Sendable { case skill, shortcut(String) }
    public var installDetail: InstallDetail?

    public init(kind: Kind, text: String, installDetail: InstallDetail? = nil) {
        self.installDetail = installDetail
        self.kind = kind
        self.text = text
    }
}

/// What an operation did, kept in the commit so it can be undone later.
public enum JournalOp: Codable, Sendable, Hashable {
    case adopt(name: String, originals: [String], links: [String: String]? = [:])
    case add(name: String)
    case installMany(names: [String], project: Project?)
    case packImport(names: [String], receipt: UUID)
    case versionChange(name: String, receipt: UUID)
    case pin(name: String, wasPinned: Bool)
    case proposalTag(ProposalTagEdit)
    case toggle(name: String, harness: String, on: Bool)
    case scope(names: [String])
    case remove(name: String)
    case projectAdd(name: String, project: Project)
    case projectRemove(name: String, project: Project)
    case projectUpdate(name: String, project: Project, backup: UUID, fingerprints: [String: String], identity: String? = nil)
    case projectSetting(name: String, project: Project)
    case update(name: String, renamedTo: String? = nil)
    /// Skip a version, pin: recorded, not undone from Activity.
    case setting(name: String)
    case undo(of: String)
    case mcp(changes: [MCPChange])
    case mcpUndo(of: String, changes: [MCPChange])
    /// An agent instruction file (CLAUDE.md, AGENTS.md, …) edited in Tackroom.
    case editDoc(path: String, project: Project?)
    /// A fix for a notice (broken or extra links, copies made to match).
    case repair(name: String, entries: [RepairEntry], shortcut: ShortcutRepair? = nil)
    /// Several switches at once (a tag's skills for one agent, say): one entry, undone together.
    /// `tidied`: skills whose entries were only put back or cleared, their
    /// switches unchanged (in History, not undone).
    case toggleMany(changes: [ToggleChange], tidied: [String]? = nil)
}

public struct Plan: Codable, Sendable, Hashable {
    /// One plain sentence for Activity.
    public var title: String
    public var op: JournalOp
    /// Install previews can record each added skill as its own history entry.
    public var installedSkills: (names: [String], project: Project?)? {
        switch op {
        case .installMany(let names, let project): return (names, project)
        case .packImport(let names, _): return (names, nil)
        case .add, .projectAdd:
            let names = steps.flatMap { step -> [String] in
                guard case .commitAs(_, let operation) = step else { return [] }
                switch operation {
                case .add(let name), .projectAdd(let name, _): return [name]
                default: return []
                }
            }
            return (names.isEmpty ? op.skillNames : names, op.project)
        default: return nil
        }
    }

    public var actor: String
    public var preview: [PreviewLine]
    public var steps: [Step]
    /// Something blocks this plan (shown instead of the confirm button).
    public var blocker: String?
    public internal(set) var retryableBlocker: Bool?
    public internal(set) var adoptionReview: AdoptionReview?
    public internal(set) var adoptionAccessPath: String?
    var installFingerprints: [String: String]?
    var approvalToken: UUID?
    var batch: String?
    var exclusiveTarget: ToggleChange?
    /// Membership and authorization reviewed while building a pack-wide plan.
    var packAuthorization: [String: LockEntry]?
    public enum UpdatePreference: String, Codable, Sendable { case skip, pin, unpin }
    public internal(set) var updatePreference: UpdatePreference?
    public var isPackSync: Bool {
        if case .setting = op { return packAuthorization != nil }
        return false
    }
    var recordEmptyCommit: Bool?
    public internal(set) var mcpFiles: [MCPFilePreview]?
    public internal(set) var mcpKeyNames: [String]?
    public internal(set) var mcpKeychainPreviews: [MCPKeychainPreview]?
    public var mcpHasParkedEnvironment: Bool {
        steps.contains {
            guard let change = $0.mcpChange else { return false }
            return (change.before.parked ?? change.after.parked)?.restoreEnv == true
        }
    }
    var undoProject: Project?
    /// 復原的操作名稱會改成 .undo，仍要保留原來核對收據的對象。
    var undoProjectUpdateName: String?
    var reviewedSkillNames: [String] { undoProjectUpdateName.map { [$0] } ?? op.skillNames }
    var projectBinding: ProjectBinding?
    var projectUpdateTargets: [String: String]?
    var requiresRegisteredProject: Bool?
    var projectUpdateResumeAt: Int?
    /// The folder settings the plan was worked out with (`made(with:)`).
    /// The app refuses to run it once those have changed.
    public var adaptersKey: Int?
    /// The confirm button's label when 「確認」 undersells it (moving files to the Trash).
    public internal(set) var confirmTitle: String?

    public init(title: String, op: JournalOp, actor: String, preview: [PreviewLine], steps: [Step], blocker: String?) {
        self.title = title
        self.op = op
        self.actor = actor
        self.preview = preview
        self.steps = steps
        self.blocker = blocker
        projectBinding = op.project.flatMap { ProjectBinding($0.path) }
    }
}


// MARK: - Operations

public extension JournalOp {
    /// The skill this operation was about (both names for a rename), if any.
    var skillNames: [String] {
        switch self {
        case .versionChange(let name, _), .adopt(let name, _, _), .add(let name), .pin(let name, _), .toggle(let name, _, _), .remove(let name),
             .projectAdd(let name, _), .projectRemove(let name, _), .projectUpdate(let name, _, _, _, _),
             .projectSetting(let name, _), .setting(let name), .repair(let name, _, _):
            return [name]
        case .installMany(let names, _), .scope(let names), .packImport(let names, _): return names
        case .proposalTag(let change): return [change.name]
        case .update(let name, let renamed):
            return [name] + (renamed.map { [$0] } ?? [])
        case .toggleMany(let changes, let tidied):
            return (changes.map(\.name) + (tidied ?? [])).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        case .undo, .editDoc, .mcp, .mcpUndo:
            return []
        }
    }
}

public struct ToggleChange: Codable, Sendable, Hashable {
    public var name: String
    public var harness: String
    public var on: Bool
    public init(name: String, harness: String, on: Bool) { self.name = name; self.harness = harness; self.on = on }
}


extension JournalOp {
    var project: Project? {
        switch self {
        case .projectAdd(_, let project), .projectRemove(_, let project), .projectUpdate(_, let project, _, _, _),
             .projectSetting(_, let project): return project
        case .editDoc(_, let project), .installMany(_, let project): return project
        default: return nil
        }
    }
}

public struct ProposalTagEdit: Codable, Sendable, Hashable {
    var name: String
    var tag: String
    var before: [String]
    var after: [String]
    var createsTag: Bool
    var removesTag: Bool

    var reversed: Self {
        Self(name: name, tag: tag, before: after, after: before, createsTag: removesTag, removesTag: createsTag)
    }
}
