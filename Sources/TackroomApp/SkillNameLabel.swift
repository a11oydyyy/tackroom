import SwiftUI

/// 只為容易截成同一段的長名稱標出中間不同的詞，保留大小寫和分隔符號。
struct SkillNameDifference: Equatable {
    let prefix: String
    let word: String
    let suffix: String

    static func find(in names: [String]) -> [String: Self] {
        let names = names.filter { $0.count >= 28 }.sorted()
        var result: [String: Self] = [:]
        for (a, b) in zip(names, names.dropFirst()) {
            let prefix = a.commonPrefix(with: b, options: .literal)
            guard let split = prefix.lastIndex(where: { "-_./:".contains($0) }) else { continue }
            let start = prefix.distance(from: prefix.startIndex, to: split) + 1
            func parts(_ name: String) -> Self? {
                let tail = name.dropFirst(start)
                guard let end = tail.firstIndex(where: { "-_./:".contains($0) }), end != tail.startIndex else { return nil }
                return Self(prefix: String(name.prefix(start)), word: String(tail[..<end]), suffix: String(tail[end...]))
            }
            if let left = parts(a), let right = parts(b), left.suffix == right.suffix, left.word != right.word {
                result[a] = left
                result[b] = right
            }
        }
        return result
    }
}

private struct SkillDifferencesKey: EnvironmentKey {
    static let defaultValue: [String: SkillNameDifference] = [:]
}

extension EnvironmentValues {
    var skillDifferences: [String: SkillNameDifference] {
        get { self[SkillDifferencesKey.self] }
        set { self[SkillDifferencesKey.self] = newValue }
    }
}

struct SkillNameLabel: View {
    @Environment(\.skillDifferences) private var differences
    let name: String
    var match: SkillSearchHit? = nil

    var body: some View {
        if let match, match.source == .name {
            Text(highlightedName(match))
        } else if let parts = differences[name] {
            Text(highlighted(parts))
        } else {
            Text(verbatim: name)
        }
    }

    private func highlightedName(_ match: SkillSearchHit) -> AttributedString {
        guard let parts = differences[name] else { return match.marked() }
        var label = highlighted(parts)
        if let range = Range(match.range, in: label) {
            label[range].backgroundColor = Theme.brand.opacity(0.16)
        }
        return label
    }

    private func highlighted(_ parts: SkillNameDifference) -> AttributedString {
        var word = AttributedString(parts.word)
        word.foregroundColor = Theme.brand
        return AttributedString(parts.prefix) + word + AttributedString(parts.suffix)
    }
}
