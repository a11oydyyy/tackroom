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
            if let placement, let deployed = store.deploymentSource(placement, entry: entry) { return deployed }
            if let placement, let variant = store.linkedVariantPath(for: placement, entry: entry) {
                return .init(path: variant, scope: placement.scope, managed: true, inStore: true)
            }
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
            progress.saved()
            // On a fresh home there may have been no directory to watch yet.
            if hasScanned { startWatching() }
            let id = request.id
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(request.clipboardPrompt, forType: .string) else {
                try queue.cancel(id)
                throw TackroomError.invalid(L("無法複製解釋提示。"))
            }
            showToast(L("已複製。請貼到正在使用的 agent（需已連接 Tackroom MCP）。"), plain: true)
        } catch { errorMessage = error.localizedDescription }
        refreshExplanations()
    }

    func cancelExplanation(_ request: ExplainRequest) {
        // A reply can win the race with cancellation; show whichever state made it to disk.
        do {
            try explainQueue.cancel(request.id)
            progress.saved()
        }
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
            L("請使用 Tackroom 的 MCP 回覆 skill 說明請求 \(id)。以淺白文字說明其功能、會存取的檔案或網路，以及需注意的事項。")
        case .update:
            L("請使用 Tackroom 的 MCP 回覆更新說明請求 \(id)。以淺白文字說明此次更新的變更、會存取的檔案或網路，以及需注意的事項。")
        }
    }
}

struct ExplainControls: View {
    @EnvironmentObject private var model: AppModel
    let subject: ExplainRequest.Subject?
    /// Only the pending state, for pages that ask from a menu.
    var quiet = false

    var body: some View {
        if quiet {
            // Asked from the 「⋯」 menu; this line shows only while an answer is pending.
            if let waiting = model.explanation(for: subject, status: .waiting) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                    Text(L("等待 agent 回覆…")).font(.system(size: 12)).foregroundStyle(Theme.ink2)
                    Button(L("取消")) { model.cancelExplanation(waiting) }
                        .buttonStyle(HoverTint(radius: 8, hPad: 6, height: 22))
                        .font(.system(size: 12)).foregroundStyle(Theme.ink)
                }
            }
        } else if let waiting = model.explanation(for: subject, status: .waiting) {
            HStack(spacing: 8) {
                PillButton(title: L("等待 agent 回覆…")) {}
                    .disabled(true)
                Button(L("取消")) { model.cancelExplanation(waiting) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink2)
            }
        } else {
            PillButton(title: L("取得 agent 說明")) {
                if let subject { model.askForExplanation(subject) }
            }
            .disabled(subject == nil)
        }
    }
}

struct AgentExplanationCard: View {
    @EnvironmentObject private var model: AppModel
    let request: ExplainRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Agent 說明"))
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.ink2)
                .hint(L("由 agent 撰寫，僅供參考，內容可能有誤。請以 Tackroom 的檢查結果與實際檔案為準。"))
            if let answer = request.answer {
                Text(verbatim: answer)
                    .font(.system(size: 13.5)).foregroundStyle(Theme.ink)
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let agent = request.answeredBy, let date = request.answeredAt {
                let time = date.formatted(date: .abbreviated, time: .shortened)
                Text(L("回報為 \(model.adapter(agent)?.name ?? agent) · \(time)"))
                    .font(.system(size: 11)).foregroundStyle(Theme.ink3)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// Refresh the binding when the shown copy changes or the watcher rescans it.
struct SkillExplanation<Leading: View>: View {
    @EnvironmentObject private var model: AppModel
    let group: SkillGroup
    @ViewBuilder var leading: Leading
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
            leading
            ExplainControls(subject: subject, quiet: true)
            if let request = model.explanation(for: subject, status: .answered) {
                AgentExplanationCard(request: request)
            }
        }
        // The 「⋯」 menu asks about this subject.
        .preference(key: ExplainSubjectKey.self, value: subject)
        .whenChanged(of: watchedPath, initial: true) { _, path in
            model.explanationWatchedPath = path
            if model.hasScanned { model.watchExplanation() }
        }
        .onDisappear {
            if model.explanationWatchedPath == watchedPath {
                model.explanationWatchedPath = nil
                if model.hasScanned { model.watchExplanation() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            focusRevision += 1
        }
        .task(id: key) {
            guard let source = key.source else { return }
            let store = model.operations.store
            let name = key.name
            let hash = await model.tracked(L("正在讀取技能內容…"), priority: .utility) {
                try? source.contentHash(for: name, store: store)
            }.value
            guard !Task.isCancelled, let hash else { return }
            loaded = Binding(key: key, subject: .skill(name: name, source: source, hash: hash))
        }
    }
}


struct ExplainSubjectKey: PreferenceKey {
    static let defaultValue: ExplainRequest.Subject? = nil
    static func reduce(value: inout ExplainRequest.Subject?, nextValue: () -> ExplainRequest.Subject?) {
        value = value ?? nextValue()
    }
}
