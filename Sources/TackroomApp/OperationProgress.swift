import SwiftUI
import TackroomKit

@MainActor
final class OperationProgress: ObservableObject {
    enum Priority: Int { case background, foreground, write }

    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let priority: Priority
        var visible: Bool
        var completed = 0
        var total: Int?
        /// The control or pane that started the work (`WorkPlace`).
        var place: String?
        var section: SidebarItem = .overview
        let started = Date()

        var fraction: Double? { total.map { Double(completed) / Double(max($0, 1)) } }
    }

    /// 未由按鈕或面板接手的工作，同一區域只顯示優先級最高的一個。
    @Published private(set) var sidebar: [SidebarItem: Entry] = [:]
    @Published private(set) var current: Entry?
    /// Work shown where it was started, by place.
    @Published private(set) var placed: [String: Entry] = [:]
    /// How the last work at each place ended, so its control can confirm success.
    // 按鈕在 placed 移除工作後才讀取結果。先記下結果，避免靜默掃描也讓所有按鈕重繪。
    private(set) var finished: [String: Finish] = [:]
    private var running: [Entry] = []
    private var hosts: [String: Int] = [:]

    struct Finish: Equatable {
        let id: UUID
        let succeeded: Bool
        let lasted: TimeInterval
    }

    @discardableResult
    func begin(_ title: String, priority: Priority = .foreground, at place: String? = nil, quiet: Bool = false, section: SidebarItem = .overview) -> UUID {
        // Quiet work is shown only once it has run 0.2 s, so a quick preview shows nothing.
        var entry = Entry(title: title, priority: priority, visible: priority != .background && !quiet)
        entry.place = place
        switch place {
        case WorkPlace.updateCheck, WorkPlace.updateBatchPreview, WorkPlace.updateLoad: entry.section = .updates
        case WorkPlace.scan: entry.section = .overview
        case WorkPlace.mcpRead: entry.section = .mcp
        case WorkPlace.proposalPreview: entry.section = .proposals
        case let key? where key.hasPrefix("update-apply:") || key.hasPrefix("pack:"): entry.section = .updates
        case let key? where key.hasPrefix("doc-save:"): entry.section = .docs
        default: entry.section = section
        }
        running.append(entry)
        if entry.visible {
            publish()
        } else {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard let self, let index = self.running.firstIndex(where: { $0.id == entry.id }) else { return }
                self.running[index].visible = true
                self.publish()
            }
        }
        return entry.id
    }

    func report(_ id: UUID, completed: Int, total: Int) {
        guard total > 0, (0...total).contains(completed),
              let index = running.firstIndex(where: { $0.id == id }),
              running[index].total == nil || (running[index].total == total && completed > running[index].completed) else { return }
        running[index].completed = completed
        running[index].total = total
        publish()
    }

    /// The control being pressed, while its action runs: a preview its action
    /// starts is shown on it (`AppModel.propose`).
    private var pressedPlace: String?

    func pressing(_ place: String, _ action: () -> Void) {
        pressedPlace = place
        action()
        pressedPlace = nil
    }

    /// A short reason a control could not do what it was pressed for, shown
    /// beside it for a moment (`ReasonBubble`), by place.
    @Published private(set) var problems: [String: Problem] = [:]

    struct Problem: Equatable {
        let id = UUID()
        let message: String
    }

    /// Says `message` beside the control of `place` for 3 s.
    func problem(_ message: String, at place: String, for duration: Duration = .seconds(3)) {
        let problem = Problem(message: message)
        problems[place] = problem
        Task { [weak self] in
            try? await Task.sleep(for: duration)
            if self?.problems[place] == problem { self?.problems[place] = nil }
        }
    }

    /// The pressed control's place, without taking it.
    var pressed: String? { pressedPlace }

    /// The pressed control's place, once.
    func takePressed() -> String? {
        defer { pressedPlace = nil }
        return pressedPlace
    }

    /// Work that leads on to something else (a preview that opens its sheet):
    /// its control returns to its label without a checkmark.
    func endWithoutCheck(at place: String) { markFailed(at: place) }

    /// Work whose value cannot say it failed: its caller says so once it knows.
    func markFailed(at place: String) {
        guard let last = finished[place] else { return }
        finished[place] = Finish(id: last.id, succeeded: false, lasted: last.lasted)
    }

    func finish(_ id: UUID, succeeded: Bool = true) {
        if let entry = running.first(where: { $0.id == id }), let place = entry.place {
            finished[place] = Finish(id: id, succeeded: succeeded, lasted: Date().timeIntervalSince(entry.started))
        }
        running.removeAll { $0.id == id }
        publish()
    }

    /// A control or pane on screen that shows its own work. While one is there,
    /// that work stays out of the sidebar, so it is never shown twice.
    func host(_ place: String) {
        hosts[place, default: 0] += 1
        if hosts[place] == 1 { publish() }
    }

    func unhost(_ place: String) {
        guard let count = hosts[place] else { return }
        if count > 1 { hosts[place] = count - 1 } else { hosts[place] = nil; publish() }
    }

    func isHosted(_ place: String) -> Bool { hosts[place] != nil }

    private func publish() {
        let next = running.reversed()
            .filter { $0.visible && ($0.place.map { hosts[$0] == nil } ?? true) }
            .max { $0.priority.rawValue < $1.priority.rawValue }
        var byPlace: [String: Entry] = [:]
        for entry in running where entry.visible { if let place = entry.place { byPlace[place] = entry } }
        var sections: [SidebarItem: Entry] = [:]
        for entry in running where entry.visible && !(entry.place.map(isHosted) ?? false) {
            if let other = sections[entry.section], other.priority.rawValue > entry.priority.rawValue { continue }
            sections[entry.section] = entry
        }
        if sidebar != sections { sidebar = sections }
        if placed != byPlace { placed = byPlace }
        // 只有側欄進度真的消失才補通知，按鈕掛上或短暫掃描不應喚醒所有控制項。
        guard current != next else { return }
        current = next
        // Once, the line stayed on screen after its work had ended, with nothing left
        // to draw it again. Say so once more when everything has settled.
        settled?.cancel()
        settled = next != nil ? nil : Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self, self.current == nil else { return }
            self.objectWillChange.send()
        }
    }
    private(set) var settled: Task<Void, Never>?

}

/// Work whose value says it failed: its control returns without a checkmark.
protocol WorkOutcome {
    var workFailed: Bool { get }
}

extension Result: WorkOutcome {
    var workFailed: Bool { if case .failure = self { true } else { false } }
}

extension UpdateBatch.Result: WorkOutcome {
    var workFailed: Bool { !failures.isEmpty }
}

extension Plan: WorkOutcome {
    var workFailed: Bool { blocker != nil }
}

extension AppModel {
    /// The worker owns its lifetime, even if the initiating view goes away.
    /// `place` names the control or pane that started the work (`WorkPlace`):
    /// while it is on screen, the work is shown there and not in the sidebar.
    func tracked<T: Sendable>(_ title: String, priority: TaskPriority = .userInitiated, writing: Bool = false,
                              at place: String? = nil, quiet: Bool = false,
                              _ work: @escaping @Sendable () -> T) -> Task<T, Never> {
        let home = self.home, progress = self.progress
        let id = progress.begin(title, priority: writing ? .write : priority <= .utility ? .background : .foreground,
                                at: place, quiet: quiet, section: resultPage.sidebarItem)
        return Task.detached(priority: priority) {
            let value = Paths.$scopedHome.withValue(home) {
                WorkProgress.$observer.withValue({ completed, total in
                    Task { @MainActor in progress.report(id, completed: completed, total: total) }
                }, operation: work)
            }
            await progress.finish(id, succeeded: !((value as? WorkOutcome)?.workFailed ?? false))
            return value
        }
    }
}

/// A titled line for work in a pane, a sheet or the sidebar: the same
/// glyph as a busy button, the title, and the count when one is known.
struct ProgressLine: View {
    let title: String
    var completed = 0
    var total: Int?
    /// In a pane it comes in after 0.2 s, out of a blur, so quick work shows nothing.
    var eases = true
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let finished = total.map { completed >= $0 } ?? false
        HStack(spacing: 8) {
            // 最後一步之後仍可能在清理或驗證，只有工作本身能回報成功。
            WorkGlyph(fraction: finished ? nil : total.map { Double(completed) / Double(max($0, 1)) })
                .frame(width: 14, height: 14)
                .foregroundStyle(Theme.ink2)
            Text(title).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            if let total, total > 1, !finished {
                Text("\(completed)/\(total)").font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(Theme.ink3)
                    .contentTransition(.numericText())
            }
        }
        .foregroundStyle(Theme.ink2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(total.map { L("已完成 \(completed) 項，共 \($0) 項") } ?? L("進行中"))
        .modifier(SwapOut(shown: shown || !eases, reduceMotion: reduceMotion))
        .task {
            guard eases, !shown else { return }
            try? await Task.sleep(for: WorkMotion.appearDelay)
            guard !Task.isCancelled else { return }
            withAnimation(WorkMotion.swap(reduceMotion: reduceMotion)) { shown = true }
        }
    }
}

/// A pane's own line for work of `place`, with the count when the work reports one.
struct WorkLine: View {
    @ObservedObject var progress: OperationProgress
    let place: String
    let title: String

    var body: some View {
        let entry = progress.placed[place]
        ProgressLine(title: title, completed: entry?.completed ?? 0, total: entry?.total)
            .hostsWork(progress, place)
    }
}

// MARK: - Work shown where it started

/// Places that show their own work. Progress appears where the user pressed;
/// the sidebar is only for work whose place is not on screen
/// (checks on launch, every six hours, or after a sheet has closed).
enum WorkPlace {
    static func retry(_ id: String) -> String { "retry:" + id }
    static func pack(_ id: String) -> String { "pack:" + id }
    static func row(_ name: String, _ item: SidebarItem) -> String { "row:\(item):\(name)" }
    static let updateCheck = "update-check"
    static func docSave(_ path: String) -> String { "doc-save:" + path }
    static let assistantModels = "assistant-models"
    static let proposalPreview = "proposal-preview"
    static let updateBatchPreview = "update-batch-preview"
    static let compare = "compare"
    static func updateApply(_ id: String) -> String { "update-apply:" + id }
    static let scan = "scan"
    static let adaptation = "adaptation"
    static let updateLoad = "update-load"
    static let skillText = "skill-text"
    static let health = "health"
    static let pluginStatus = "plugin-status"
    static let mcpRead = "mcp-read"
    static let projects = "projects"
    static let cliInstall = "cli-install"
    static let autoTag = "auto-tag"

    /// The preview a control starts: each control names its own, so only the one pressed turns.
    static func preview(_ id: String) -> String { "preview:" + id }
    /// A decision on one agent request, by button.
    static func request(_ id: UUID, _ choice: String) -> String { "request:\(id.uuidString):" + choice }
}

private enum WorkingHereKey: EnvironmentKey { static let defaultValue = false }
private enum OperationProgressKey: EnvironmentKey { static let defaultValue: OperationProgress? = nil }

extension EnvironmentValues {
    /// The window's progress, so a plain control can show the preview it starts.
    var operationProgress: OperationProgress? {
        get { self[OperationProgressKey.self] }
        set { self[OperationProgressKey.self] = newValue }
    }

    /// A control busy with its own work: it stays at full strength while disabled.
    var workingHere: Bool {
        get { self[WorkingHereKey.self] }
        set { self[WorkingHereKey.self] = newValue }
    }
}

extension View {
    /// A control busy with its own work stays at full strength while disabled,
    /// and work tracked at a place stays out of the sidebar.
    @ViewBuilder func marksWork(_ source: WorkSource?) -> some View {
        switch source {
        case .place(let progress, let place): modifier(PlaceWorking(progress: progress, place: place))
        case .active(let running): modifier(ActiveWorking(running: running))
        case nil: self
        }
    }

    /// Keeps the work of `place` out of the sidebar while this view is on screen.
    func hostsWork(_ progress: OperationProgress, _ place: String) -> some View {
        modifier(HostsWork(progress: progress, place: place))
    }
}

private struct PlaceWorking: ViewModifier {
    @ObservedObject var progress: OperationProgress
    let place: String
    /// A control waiting for other work (`waitsWhile`) keeps its look too.
    @Environment(\.workingHere) private var outer

    func body(content: Content) -> some View {
        content.environment(\.workingHere, outer || progress.placed[place] != nil)
    }
}

private struct ActiveWorking: ViewModifier {
    let running: Bool
    @Environment(\.workingHere) private var outer

    func body(content: Content) -> some View {
        content.environment(\.workingHere, outer || running)
    }
}

private struct HostsWork: ViewModifier {
    let progress: OperationProgress
    let place: String

    func body(content: Content) -> some View {
        content
            .onAppear { progress.host(place) }
            .onDisappear { progress.unhost(place) }
    }
}
