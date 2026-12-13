import Foundation

/// Resolve once for the entire source, before filtering or selecting a page.
/// A folder name is a destination, not the identity of a pack member.
public struct InstallReview: Sendable, Equatable {
    public struct Member: Identifiable, Sendable, Hashable {
        public var id: String { skill.path }
        public let skill: FoundSkill
        public let name: String
        public let existing: String?
        public let reuse: Bool
        public let required: Bool
        public let canTakeOver: Bool
        public var separate: Bool { !reuse && name != skill.name }
    }

    public let members: [Member]
    public let source: String
    let ref: String?
    let folder: String?
    let origins: [String: SkillOrigin]
    let binding: SkillPack?
    let takeover: Bool
    let lock: Lockfile
    let settings: SkillPackSettings?

    private struct Identity: Hashable {
        let family: String
        let path: String
        let ref: String?
        let name: String

        init(_ source: String, _ path: String?, _ ref: String?, _ name: String) {
            family = SkillFamily.key(source: source) ?? source
            self.path = path == "." ? "" : path ?? ""
            self.ref = ref
            self.name = name
        }
    }

    public init(_ found: [FoundSkill], source: String, ref: String? = nil, sourceFolder: String? = nil,
                origins: [String: SkillOrigin] = [:], lock: Lockfile, localNames: Set<String> = [],
                binding: SkillPack? = nil, takingOver: Bool = false) {
        self.source = source
        self.ref = ref
        folder = sourceFolder
        self.origins = origins
        self.lock = lock
        self.binding = binding
        takeover = takingOver
        var known: [Identity: String] = [:]
        var occupied: [String: String] = [:]
        var existingSettings: SkillPackSettings?
        let family = SkillFamily.key(source: source)
        for local in localNames.sorted() { occupied[local.lowercased()] = local }
        for name in lock.skills.keys.sorted() {
            guard let entry = lock.skills[name] else { continue }
            occupied[name.lowercased()] = name
            let identity = Identity(entry.source, entry.path, entry.ref, entry.upstreamName ?? name)
            known[identity] = name
            if let pack = entry.pack, entry.ref == ref, pack.sourceFolder == sourceFolder,
               (family != nil && family == identity.family || source.hasPrefix("local:") && entry.source == source) {
                existingSettings = pack
            }
        }
        settings = existingSettings
        var bound: [String: String] = [:]
        for name in binding?.members ?? [] { bound[lock.skills[name]?.upstreamName ?? name] = name }
        var reserved = Set(occupied.keys).union(found.map { $0.name.lowercased() })
        var assigned: [String: String] = [:]
        var rows: [Member] = []
        for skill in found {
            let origin = origins[skill.path]?.source ?? source
            let identity = Identity(origin, skill.pathInSource, ref, skill.name)
            let key = skill.name.lowercased()
            let required = bound[skill.name]
            let same = known[identity]
            let existing = required ?? same ?? occupied[key]
            let eligible = existing == skill.name && required == nil && same == nil &&
                (lock.skills[skill.name]?.canJoinImportedPack ?? localNames.contains(skill.name))
            let reuse = required == nil && same != nil
            let name: String
            if let managed = required ?? same {
                name = managed
            } else if (assigned[key] == nil || assigned[key] == origin) && (existing == nil || eligible && takingOver) {
                name = skill.name
            } else {
                let family = sourceFolder ?? String(identity.family.split(separator: ":").last ?? "")
                let label = URL(fileURLWithPath: family).deletingPathExtension().lastPathComponent
                name = Self.uniqueName(label, skill.name, reserved: &reserved)
            }
            assigned[name.lowercased()] = origin
            rows.append(Member(skill: skill, name: name, existing: existing, reuse: reuse,
                               required: required != nil, canTakeOver: eligible))
        }
        members = rows
    }

    private static func uniqueName(_ pack: String, _ skill: String, reserved: inout Set<String>) -> String {
        func slug(_ text: String, fallback: String) -> String {
            let parts = text.lowercased().split { !$0.isASCII || !($0.isLetter || $0.isNumber) }
            return parts.isEmpty ? fallback : parts.joined(separator: "-")
        }
        let prefix = slug(pack, fallback: "pack").prefix(28).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let stem = prefix + "-" + slug(skill, fallback: "skill")
        var number = 1
        while true {
            let suffix = number == 1 ? "" : "-\(number)"
            let name = stem.prefix(64 - suffix.count).trimmingCharacters(in: CharacterSet(charactersIn: "-")) + suffix
            if reserved.insert(name).inserted { return name }
            number += 1
        }
    }
}

/// A portable agent entry needs a matching folder and frontmatter name. Apply
/// the same transformation to private install copies and immutable update exports.
struct SkillNamespace {
    let original: String
    let name: String

    func apply(in directory: URL) throws {
        guard NewSkill.nameProblem(name) == nil, SkillName.isSafe(original) else { throw FoundSkill.changed }
        guard try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw FoundSkill.changed
        }
        let url = directory.appendingPathComponent("SKILL.md")
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw FoundSkill.changed }
        let text = try String(contentsOf: url, encoding: .utf8)
        guard let header = Frontmatter.parse(text), header.name == nil || header.name == original else {
            throw FoundSkill.changed
        }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.components(separatedBy: newline)
        guard let end = lines.indices.dropFirst().first(where: { lines[$0].trimmingCharacters(in: .whitespaces) == "---" }) else {
            throw FoundSkill.changed
        }
        let keys = (1..<end).filter { lines[$0].range(of: #"^name[ \t]*:"#, options: .regularExpression) != nil }
        guard keys.count <= 1 else { throw FoundSkill.changed }
        if let index = keys.first {
            var stop = index + 1
            while stop < end && lines[stop].first?.isWhitespace == true && !lines[stop].trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                stop += 1
            }
            lines.replaceSubrange(index..<stop, with: ["name: " + name])
        } else {
            lines.insert("name: " + name, at: 1)
        }
        let updated = lines.joined(separator: newline)
        guard Frontmatter.parse(updated)?.name == name else { throw FoundSkill.changed }
        try updated.write(to: url, atomically: true, encoding: .utf8)
        if let mode = attributes[.posixPermissions] as? NSNumber {
            try FileManager.default.setAttributes([.posixPermissions: mode.intValue & 0o777], ofItemAtPath: url.path)
        }
    }
}

extension InstallReview.Member {
    func prepared(in parent: URL = FileManager.default.temporaryDirectory) throws -> FoundSkill {
        guard name != skill.name else { return skill }
        try skill.validateReview()
        let fm = FileManager.default
        let root = parent.appendingPathComponent("tackroom-member-" + UUID().uuidString)
        let directory = root.appendingPathComponent(name)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            guard SkillName.isSafe(name), try directoryIsReal(skill.path) else { throw FoundSkill.changed }
            try fm.copyItem(atPath: skill.path, toPath: directory.path)
            guard try directoryIsReal(directory.path),
                  try Scanner.removalFingerprint(at: directory.path, forInstall: true) == skill.fingerprint else {
                throw FoundSkill.changed
            }
            try SkillNamespace(original: skill.name, name: name).apply(in: directory)
            guard var result = SkillFinder.find(in: directory.path).first, result.name == name else { throw FoundSkill.changed }
            result.upstreamName = skill.name
            result.originalHash = skill.contentHash
            result.pathInSource = skill.pathInSource
            return result
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
    }

    private func directoryIsReal(_ path: String) throws -> Bool {
        try FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType == .typeDirectory
    }
}
