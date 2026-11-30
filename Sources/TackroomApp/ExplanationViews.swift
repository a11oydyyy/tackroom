import AppKit
import SwiftUI
import TackroomKit

extension AppModel {
    var explainQueue: ExplainQueue { ExplainQueue(store: operations.store) }

    func refreshExplanations() {
        guard let requests = try? explainQueue.all() else { return }
        explainRequests = requests
        explainExpiryTask?.cancel()
        explainExpiryTask = nil
        if let deadline = requests.filter({ $0.status == .waiting }).map(\.deadline).min() {
            explainExpiryTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                    self?.refreshExplanations()
                } catch { /* A refresh rescheduled the expiry. */ }
            }
        }
    }

    func explanation(for subject: ExplainRequest.Subject?, status: ExplainRequest.Status) -> ExplainRequest? {
        guard let subject else { return nil }
        let matching = explainRequests.filter { $0.status == status && $0.matches(subject) }
        if status == .answered {
            return matching.max { ($0.answeredAt ?? $0.createdAt) < ($1.answeredAt ?? $1.createdAt) }
        }
        return matching.first
    }

    func explanationSource(for group: SkillGroup) -> SkillReader.Source? {
        guard let copy = shownCopy(of: group), copy.skillFile != nil else { return nil }
        let placement = group.placements.first { $0.copy.entryPath == copy.entryPath }
        let store = operations.store
        if let entry = lock.skills[group.name] {
            let stored = store.location(of: group.name, entry: entry)
            if copy.entryPath == stored || placement.map({ store.managesGlobalCopy($0, entry: entry) }) == true {
                return .init(path: stored, scope: .global, managed: true, inStore: entry.linkedPath == nil)
            }
        }
        if let owner = group.projectOwner {
            let snapshot = store.projectSnapshot(owner.project, group.name).path
            if copy.entryPath == snapshot {
                return .init(path: snapshot, scope: .project, managed: true, inStore: true)
            }
        }
        // Compare and explain the visible project copy, including any edits made there.
        return .init(path: copy.entryPath, scope: placement?.scope ?? .global, managed: false)
    }

    func askForExplanation(_ subject: ExplainRequest.Subject) {
        let queue = explainQueue
        do {
            let request = try queue.create(subject)
            // On a fresh home there may have been no directory to watch yet.
            if hasScanned { startWatching(catchUp: false) }
            let id = request.id
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(request.clipboardPrompt, forType: .string) else {
                try queue.cancel(id)
                throw TackroomError.invalid(L("無法複製解釋提示。"))
            }
            showToast(L("已複製，貼到你正在用的 agent（需已連上 Tackroom 的 MCP）"), plain: true)
        } catch { errorMessage = error.localizedDescription }
        refreshExplanations()
    }

    func cancelExplanation(_ request: ExplainRequest) {
        // A reply can win the race with cancellation; show whichever state made it to disk.
        do { try explainQueue.cancel(request.id) }
        catch {
            refreshExplanations()
            if explainRequests.contains(where: { $0.id == request.id && $0.status == .waiting }) {
                errorMessage = error.localizedDescription
            }
            return
        }
        refreshExplanations()
    }
}

extension ExplainRequest {
    var clipboardPrompt: String {
        switch kind {
        case .skill:
            L("請用 Tackroom 的 MCP 回答 skill 解釋請求 \(id)。用白話說明它做什麼、會碰到哪些檔案或網路，以及有什麼要注意的。")
        case .update:
            L("請用 Tackroom 的 MCP 回答更新解釋請求 \(id)。用白話說明這次更新改了什麼、會碰到哪些檔案或網路，以及有什麼要注意的。")
        }
    }
}

struct ExplainControls: View {
    @Environment(AppModel.self) private var model
    let subject: ExplainRequest.Subject?

    var body: some View {
        if let waiting = model.explanation(for: subject, status: .waiting) {
            HStack(spacing: 8) {
                PillButton(title: L("等待 agent 回答…")) {}
                    .disabled(true)
                Button(L("取消")) { model.cancelExplanation(waiting) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink2)
            }
        } else {
            PillButton(title: L("請 agent 解釋")) {
                if let subject { model.askForExplanation(subject) }
            }
            .disabled(subject == nil)
        }
    }
}

struct AgentExplanationCard: View {
    @Environment(AppModel.self) private var model
    let request: ExplainRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Agent 的白話說明"))
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.ink2)
                .hint(L("由 agent 撰寫，可能有錯，只供參考。實際內容以 Tackroom 的檢查與檔案為準。"))
            if let answer = request.answer {
                Text(verbatim: answer)
                    .font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let agent = request.answeredBy, let date = request.answeredAt {
                let time = date.formatted(date: .abbreviated, time: .shortened)
                Text(L("自稱 \(model.adapter(agent)?.name ?? agent) · \(time)"))
                    .font(.system(size: 11)).foregroundStyle(Theme.ink3)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// Refresh the binding when the shown copy changes or the watcher rescans it.
struct SkillExplanation: View {
    @Environment(AppModel.self) private var model
    let group: SkillGroup
    @State private var loaded: Binding?
    @State private var focusRevision = 0

    private struct Key: Equatable {
        let name: String
        let source: SkillReader.Source?
        let scan: Date?
        let focusRevision: Int
    }

    private struct Binding {
        let key: Key
        let subject: ExplainRequest.Subject
    }

    var body: some View {
        let key = Key(name: group.name, source: model.explanationSource(for: group), scan: model.lastScan, focusRevision: focusRevision)
        let subject = loaded?.key == key ? loaded?.subject : nil
        let watchedPath = key.source?.path
        VStack(alignment: .leading, spacing: 10) {
            ExplainControls(subject: subject)
            if let request = model.explanation(for: subject, status: .answered) {
                AgentExplanationCard(request: request)
            }
        }
        .onChange(of: watchedPath, initial: true) { _, path in
            model.explanationWatchedPath = path
            if model.hasScanned { model.startWatching(catchUp: false) }
        }
        .onDisappear {
            if model.explanationWatchedPath == watchedPath {
                model.explanationWatchedPath = nil
                if model.hasScanned { model.startWatching(catchUp: false) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            focusRevision += 1
        }
        .task(id: key) {
            guard let source = key.source else { return }
            let store = model.operations.store
            let name = key.name
            let hash = await Task.detached(priority: .utility) {
                try? source.contentHash(for: name, store: store)
            }.value
            guard !Task.isCancelled, let hash else { return }
            loaded = Binding(key: key, subject: .skill(name: name, source: source, hash: hash))
        }
    }
}
