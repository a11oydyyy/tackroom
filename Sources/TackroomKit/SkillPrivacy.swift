import Foundation

enum SkillPrivacy {
    /// Names excluded from shared material.
    static func isPrivate(_ name: String) -> Bool {
        let lower = name.lowercased()
        if [".env", ".netrc", ".npmrc", ".pypirc", "id_rsa", "id_ed25519", "id_ecdsa", "credentials.json", ".git", ".ds_store",
            "node_modules", "__pycache__", ".venv", ".git-credentials", ".aws", ".ssh", ".gnupg", ".kube", ".docker",
            ".config", "credentials", "secrets.json", "token.json", ".htpasswd", ".envrc", ".direnv"].contains(lower) { return true }
        if lower.hasPrefix(".env.") { return true }
        // Databases go with their journal and write-ahead files, which hold the same data.
        for db in [".sqlite", ".sqlite3", ".db"] {
            for side in ["", "-wal", "-shm", "-journal"] where lower.hasSuffix(db + side) { return true }
        }
        return [".pem", ".key", ".p8", ".p12", ".pfx", ".keychain", ".pyc"].contains { lower.hasSuffix($0) }
    }

    static func privatePrefix(in path: String) -> String? {
        let parts = path.split(separator: "/")
        guard let first = parts.firstIndex(where: { isPrivate(String($0)) }) else { return nil }
        return parts[...first].joined(separator: "/")
    }

    private static let privateKeyMarker = try! NSRegularExpression(
        pattern: #"-----(?:BEGIN|END) (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----|---- (?:BEGIN|END) SSH2 ENCRYPTED PRIVATE KEY ----|PuTTY-User-Key-File-[0-9]+:"#)

    static func hasPrivateKey(_ text: String?) -> Bool {
        guard let text else { return false }
        return privateKeyMarker.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
