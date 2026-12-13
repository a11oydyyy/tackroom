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
    }

    @Published private(set) var current: Entry?
    private var running: [Entry] = []

    @discardableResult
    func begin(_ title: String, priority: Priority = .foreground) -> UUID {
        let entry = Entry(title: title, priority: priority, visible: priority != .background)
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

    func finish(_ id: UUID) {
        running.removeAll { $0.id == id }
        publish()
    }

    private func publish() {
        let next = running.reversed().filter(\.visible).max { $0.priority.rawValue < $1.priority.rawValue }
        if current != next { current = next }
    }

    /// Small metadata edits have already returned by the next display frame.
    func saved() {
        guard current == nil else { return }
        let id = begin(L("已儲存"))
        report(id, completed: 1, total: 1)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            self?.finish(id)
        }
    }
}

extension AppModel {
    /// The worker owns its lifetime, even if the initiating view goes away.
    func tracked<T: Sendable>(_ title: String, priority: TaskPriority = .userInitiated, writing: Bool = false,
                              _ work: @escaping @Sendable () -> T) -> Task<T, Never> {
        let home = self.home, progress = self.progress
        let id = progress.begin(title, priority: writing ? .write : priority <= .utility ? .background : .foreground)
        return Task.detached(priority: priority) {
            let value = Paths.$scopedHome.withValue(home) {
                WorkProgress.$observer.withValue({ completed, total in
                    Task { @MainActor in progress.report(id, completed: completed, total: total) }
                }, operation: work)
            }
            await progress.finish(id)
            return value
        }
    }
}

struct ProgressLine: View {
    let title: String
    var completed = 0
    var total: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let total, total > 1 {
                    Text("\(completed)/\(total)").font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.ink2)
                }
            }
            ProgressView(value: total.map { Double(completed) / Double($0) })
                .progressViewStyle(.linear).controlSize(.small).tint(Theme.brand)
                .accessibilityLabel(title)
        }
        .foregroundStyle(Theme.ink)
    }
}

struct OperationIndicator: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ProgressOverlay(progress: model.progress)
    }
}

private struct ProgressOverlay: View {
    @ObservedObject var progress: OperationProgress

    var body: some View {
        if let entry = progress.current {
            ProgressLine(title: entry.title, completed: entry.completed, total: entry.total)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: 300)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Theme.line, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.09), radius: 8, y: 2)
                .padding(.bottom, 16)
                .allowsHitTesting(false)
        }
    }
}
