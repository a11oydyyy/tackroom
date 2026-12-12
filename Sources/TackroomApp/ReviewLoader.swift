import Combine

/// 查詢只接受目前選項的結果。切換選項後、下一次 .task 開始前也不能使用上一份預覽。
@MainActor
final class ReviewLoader<Input: Equatable & Sendable, Output: Sendable>: ObservableObject {
    private var generation = 0
    @Published private var ready: (Input, Output)?

    func value(for input: Input?) -> Output? {
        guard let ready, ready.0 == input else { return nil }
        return ready.1
    }

    func load(_ input: Input?, using work: @escaping @Sendable (Input) -> Output) async {
        guard !Task.isCancelled else { return }
        generation += 1
        let request = generation
        if ready != nil { ready = nil }
        guard let input else { return }
        let result = await Task.detached(priority: .userInitiated) { work(input) }.value
        guard !Task.isCancelled, request == generation else { return }
        ready = (input, result)
    }
}
