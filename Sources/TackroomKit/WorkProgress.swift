/// Optional, scoped to a single caller. Observers never control execution.
public enum WorkProgress {
    @TaskLocal public static var observer: (@Sendable (Int, Int) -> Void)?

    /// A batch is measured in reviewed items. Only a single plan reports steps.
    static func forEachItem<T>(_ items: [T], perform: (Int, T) throws -> Void) rethrows {
        guard items.count > 1 else {
            if let item = items.first { try perform(0, item) }
            return
        }
        report(0, of: items.count)
        for (index, item) in items.enumerated() {
            try $observer.withValue(nil) { try perform(index, item) }
            report(index + 1, of: items.count)
        }
    }

    public static func report(_ completed: Int, of total: Int) {
        guard total > 0, completed % max(total / 100, 1) == 0 || completed == total else { return }
        observer?(completed, total)
    }
}
