import Foundation

public enum SkillSort: String, CaseIterable, Identifiable, Sendable {
    case smart, name, installed, modified, usage

    public var id: String { rawValue }
}

/// Sort keys prepared once per row, before comparing skills.
public struct SkillOrder: Sendable {
    public let name: String
    public let pinIndex: Int?
    public let usageCount: Int?
    public let addedDate: Date?
    public let modifiedDate: Date?

    public init(name: String, pinIndex: Int?, usageCount: Int?, addedDate: Date?, modifiedDate: Date?) {
        self.name = name
        self.pinIndex = pinIndex
        self.usageCount = usageCount
        self.addedDate = addedDate
        self.modifiedDate = modifiedDate
    }

    public func precedes(_ other: Self, sort: SkillSort, reversed: Bool) -> Bool {
        if pinIndex != other.pinIndex {
            guard let pinIndex else { return false }
            guard let otherIndex = other.pinIndex else { return true }
            return pinIndex < otherIndex
        }

        switch sort {
        case .name:
            return name.localizedStandardCompare(other.name) == (reversed ? .orderedDescending : .orderedAscending)
        case .smart:
            let lhs = usageCount ?? 0, rhs = other.usageCount ?? 0
            if lhs != rhs { return lhs > rhs }
        case .usage:
            if usageCount != other.usageCount {
                guard let lhs = usageCount else { return false }
                guard let rhs = other.usageCount else { return true }
                return (lhs > rhs) != reversed
            }
        case .installed, .modified:
            let lhs = sort == .installed ? addedDate : modifiedDate
            let rhs = sort == .installed ? other.addedDate : other.modifiedDate
            if lhs != rhs {
                // Missing dates sort as older than known dates.
                guard let lhs else { return reversed }
                guard let rhs else { return !reversed }
                return (lhs > rhs) != reversed
            }
        }
        return name.localizedStandardCompare(other.name) == .orderedAscending
    }
}
