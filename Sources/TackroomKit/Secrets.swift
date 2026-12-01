import Foundation

enum Secrets {
    private static let secretKey = try! NSRegularExpression(
        pattern: #"(key|token|secret|passw|pwd|auth|bearer|credential|cookie|session|private|signature)"#, options: [.caseInsensitive])
    private static let knownToken = try! NSRegularExpression(
        pattern: #"(sk-[A-Za-z0-9_\-]{16,}|sk_(live|test)_[A-Za-z0-9]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9\-]{10,}|AIza[0-9A-Za-z_\-]{30,}|ya29\.[0-9A-Za-z_\-]{20,}|eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.|AKIA[0-9A-Z]{16}|ntn_[A-Za-z0-9]{20,}|secret_[A-Za-z0-9]{20,}|glpat-[A-Za-z0-9_\-]{16,}|Bearer\s+[A-Za-z0-9._\-]{16,})"#)
    private static let uriCredentials = try! NSRegularExpression(
        pattern: #"\b[A-Za-z][A-Za-z0-9+.-]*://[^:/@\s"'<>]*:([^/@\s"'<>]+)@"#)

    private static func hasURICredentials(_ value: String) -> Bool {
        uriCredentials.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }

    private static func maskURIPasswords(_ value: String) -> String {
        let matches = uriCredentials.matches(in: value, range: NSRange(value.startIndex..., in: value))
        let masked = NSMutableString(string: value)
        for match in matches.reversed() { masked.replaceCharacters(in: match.range(at: 1), with: "•••") }
        return masked as String
    }

    private static let uri = try! NSRegularExpression(pattern: #"\b[A-Za-z][A-Za-z0-9+.-]*://[^\s"'<>]+"#)
    private static let defaultMarker = try! NSRegularExpression(pattern: #"\$\{([A-Za-z_][A-Za-z0-9_]*):-"#)

    private static func defaults(in value: String) -> [(range: NSRange, name: String, value: String)] {
        let source = value as NSString
        var defaults: [(range: NSRange, name: String, value: String)] = []
        var end = 0
        for match in defaultMarker.matches(in: value, range: NSRange(location: 0, length: source.length))
            where match.range.location >= end {
            let start = NSMaxRange(match.range)
            var depth = 1
            for index in start..<source.length {
                switch source.character(at: index) {
                case 123 where index > start && source.character(at: index - 1) == 36: depth += 1
                case 125: depth -= 1
                default: break
                }
                if depth == 0 {
                    end = index + 1
                    if index > start {
                        defaults.append((NSRange(location: match.range.location, length: end - match.range.location),
                                         source.substring(with: match.range(at: 1)),
                                         source.substring(with: NSRange(location: start, length: index - start))))
                    }
                    break
                }
            }
        }
        return defaults
    }

    static func resolvingDefaults(_ value: String) -> String {
        let resolved = NSMutableString(string: value)
        for fallback in defaults(in: value).reversed() {
            resolved.replaceCharacters(in: fallback.range, with: resolvingDefaults(fallback.value))
        }
        return resolved as String
    }

    private static func hasSensitiveQuery(_ value: String) -> Bool {
        let source = value as NSString
        return uri.matches(in: value, range: NSRange(location: 0, length: source.length)).contains { match in
            let url = URLComponents(string: source.substring(with: match.range))
            return (url?.queryItems ?? []).contains { item in
                guard let value = item.value, !value.isEmpty else { return false }
                return looksLikeToken(value) || isLiteralSecret(item.name, value)
            }
        }
    }

    private static let connectionPassword = try! NSRegularExpression(
        pattern: #"(?:^|[;\s])(?:password|pwd|passwd)[ \t]*="#, options: [.caseInsensitive])
    private static let authenticationValue = try! NSRegularExpression(
        pattern: #"^(?:basic[ \t]+[A-Za-z0-9+/]+={0,2}|bearer[ \t]+[A-Za-z0-9._~+/\-]+=*)$"#,
        options: [.caseInsensitive])
    private static let headerFlags: Set<String> = ["--header", "-H"]
    private static let environmentFlags: Set<String> = ["--env", "-e"]

    private static func hasConnectionPassword(_ value: String) -> Bool {
        connectionPassword.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }

    private static func hasAuthenticationValue(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return authenticationValue.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
    }

    private static func hasSensitiveHeader(_ header: String) -> Bool {
        guard let colon = header.firstIndex(of: ":") else { return hasAuthenticationValue(header) }
        let name = header[..<colon].trimmingCharacters(in: .whitespaces)
        let value = header[header.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        return isSensitivePair(name, value)
    }

    private static func hasSensitiveOption(_ flag: String, value: String) -> Bool {
        if headerFlags.contains(flag) { return hasSensitiveHeader(value) }
        guard environmentFlags.contains(flag), let equals = value.firstIndex(of: "="),
              equals != value.startIndex else { return false }
        return isSensitivePair(String(value[..<equals]), String(value[value.index(after: equals)...]))
    }

    static func hasSensitiveValue(_ value: String) -> Bool {
        looksLikeToken(value) || hasAuthenticationValue(value) || hasConnectionPassword(value)
            || hasURICredentials(value) || hasSensitiveQuery(value)
            || hasSensitiveDefault(value)
    }

    private static func hasSensitiveDefault(_ value: String) -> Bool {
        defaults(in: value).contains { isSecretKey($0.name) || hasSensitiveValue($0.value) }
    }

    static func repeatsSecretEnvValue(_ value: String, secrets: some Sequence<String>) -> Bool {
        secrets.contains {
            [$0, resolvingDefaults($0)].contains { $0 == value || ($0.count >= 8 && value.contains($0)) }
        }
    }

    static let secretFlags: Set<String> = ["--token", "--api-key", "--apikey", "--key", "--secret", "--password", "--access-token",
                                           "--auth", "--auth-token", "--bearer", "--client-secret", "-t", "-k"]

    private static func isSecretKey(_ name: String) -> Bool {
        secretKey.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    static func isSensitivePair(_ name: String, _ value: String) -> Bool {
        hasSensitiveValue(value) || isLiteralSecret(name, value)
    }

    private static func isLiteralSecret(_ name: String, _ value: String) -> Bool {
        isSecretKey(name) && !isReference(value)
    }

    static func looksLikeToken(_ value: String) -> Bool {
        knownToken.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }

    /// A value that only points somewhere else (`${VAR}`, `!!js process.env.X`, `${credential:REF}`).
    static func isReference(_ value: String) -> Bool {
        let v = value.trimmingCharacters(in: .whitespaces)
        if v.isEmpty { return true }
        if !defaults(in: v).isEmpty { return false }
        if v.contains("${") || v.contains("$(") || v.contains("process.env") || v.hasPrefix("!!js") || v.hasPrefix("env:") || v.hasPrefix("op://")
            || v.contains("{env:") || v.contains("{file:") {
            return true
        }
        if v.hasPrefix("$"), v.dropFirst().allSatisfy({ $0.isUppercase || $0.isNumber || $0 == "_" }) { return true }
        return false
    }

    /// Plain-text secret in a name/value pair (env or header).
    static func isPlaintextSecret(name: String, value: String) -> Bool {
        if hasSensitiveValue(value) { return true }
        if isReference(value) { return false }
        if isSecretKey(name) && !defaults(in: value).isEmpty { return true }
        // A secret-sounding name with a real-looking value (not a flag, path or small word).
        guard isSecretKey(name) else { return false }
        let v = value.trimmingCharacters(in: .whitespaces)
        if ["true", "false", "0", "1", "yes", "no", "none", "null"].contains(v.lowercased()) { return false }
        if v.hasPrefix("/") || v.hasPrefix("~") || v.hasPrefix("http") { return false }
        return v.count >= 8
    }

    /// Splits a command line into words, honoring "…" and '…' quotes.
    static func splitCommand(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        var started = false
        for ch in line {
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch; started = true
            } else if ch.isWhitespace {
                if started || !current.isEmpty { words.append(current); current = ""; started = false }
            } else {
                current.append(ch)
            }
        }
        if started || !current.isEmpty { words.append(current) }
        return words
    }

    /// Masks secret-looking arguments and reports where they appeared.
    static func cleanArgs(_ args: [String]) -> ([String], [String]) {
        var out: [String] = []
        var spots: [String] = []
        var maskNext: String?
        for arg in args {
            if let flag = maskNext, headerFlags.contains(flag) || environmentFlags.contains(flag) {
                maskNext = nil
                if hasSensitiveOption(flag, value: arg) {
                    out.append("•••")
                    spots.append(L("參數 \(flag)"))
                    continue
                }
            }
            if let equals = arg.firstIndex(of: "=") {
                let flag = String(arg[..<equals])
                if hasSensitiveOption(flag, value: String(arg[arg.index(after: equals)...])) {
                    out.append(flag + "=•••")
                    spots.append(L("參數 \(flag)"))
                    maskNext = nil
                    continue
                }
            }
            if hasAuthenticationValue(arg) || hasConnectionPassword(arg) || hasSensitiveQuery(arg)
                || hasSensitiveDefault(arg) {
                out.append("•••")
                spots.append(L("參數"))
                maskNext = nil
                continue
            }
            if hasURICredentials(arg) {
                let masked = maskURIPasswords(arg)
                out.append(looksLikeToken(masked) ? "•••" : masked)
                spots.append(L("參數"))
                maskNext = nil
                continue
            }
            if let flag = maskNext {
                maskNext = nil
                if !isReference(arg) { out.append("•••"); spots.append(L("參數 \(flag)")); continue }
            }
            if let eq = arg.firstIndex(of: "="), arg.hasPrefix("-") {
                let flag = String(arg[..<eq]), value = String(arg[arg.index(after: eq)...])
                if (secretFlags.contains(flag.lowercased()) || isSecretKey(flag)) && !isReference(value) {
                    out.append(flag + "=•••"); spots.append(L("參數 \(flag)")); continue
                }
            }
            if headerFlags.contains(arg) || environmentFlags.contains(arg)
                || secretFlags.contains(arg.lowercased()) || (arg.hasPrefix("--") && isSecretKey(arg)) {
                out.append(arg); maskNext = arg; continue
            }
            if looksLikeToken(arg) { out.append("•••"); spots.append(L("參數")); continue }
            out.append(arg)
        }
        return (out, spots)
    }

    /// Host and path only; reports secret-looking query parameters or user info.
    static func cleanURL(_ raw: String) -> (String, [String]) {
        guard !isReference(raw) || raw.hasPrefix("http"), let comps = URLComponents(string: raw), let host = comps.host else {
            return (raw.hasPrefix("$") && isReference(raw) && !hasSensitiveValue(raw) ? raw : L("（網址）"), [])
        }
        var spots: [String] = []
        if comps.password != nil || comps.user != nil { spots.append(L("網址裡的帳號密碼")) }
        for item in comps.queryItems ?? [] where isPlaintextSecret(name: item.name, value: item.value ?? "") {
            spots.append(L("網址參數 \(item.name)"))
        }
        let port = comps.port.map { ":\($0)" } ?? ""
        let path = comps.path == "/" ? "" : comps.path
        if looksLikeToken(host + path) {
            spots.append(L("網址裡的金鑰"))
            return ("•••", spots)
        }
        return (host + port + path, spots)
    }

    static func maskURL(_ url: String) -> String {
        guard let parts = URLComponents(string: url), !looksLikeToken(parts.path) else { return "•••" }
        let address = cleanURL(url).0
        return (parts.scheme.map { $0 + "://" } ?? "") + address
            + (parts.query == nil ? "" : "?•••") + (parts.fragment == nil ? "" : "#•••")
    }

    static func fingerprintURL(_ raw: String) -> String {
        guard var url = URLComponents(string: raw), !looksLikeToken(url.host ?? "") else { return "•••" }
        if url.user != nil { url.user = "•••" }
        if url.password != nil { url.password = "•••" }
        if url.fragment != nil { url.fragment = "•••" }
        if looksLikeToken(url.path) { url.path = "/•••" }
        url.queryItems = url.queryItems?.map {
            URLQueryItem(name: $0.name, value: isSensitivePair($0.name, $0.value ?? "") ? "•••" : $0.value)
        }
        return url.string ?? "•••"
    }

    /// `npx -y pkg` (no version) or `pkg@latest`: downloads anew on each start.
    static func floatingPackage(program: String?, args: [String]) -> String? {
        guard let program else { return nil }
        let base = (program as NSString).lastPathComponent
        let runners = ["npx", "bunx", "uvx", "pnpx"]
        var rest = args[...]
        if base == "pnpm" || base == "yarn" || base == "bun" {
            guard let first = rest.first, ["dlx", "x"].contains(first) else { return nil }
            rest = rest.dropFirst()
        } else if base == "pipx" {
            guard rest.first == "run" else { return nil }
            rest = rest.dropFirst()
        } else if !runners.contains(base) {
            return nil
        }
        var skipNext = false
        for arg in rest {
            if skipNext { skipNext = false; continue }
            if arg.hasPrefix("-") {
                if ["--package", "-p", "--from"].contains(arg) { skipNext = true }
                continue
            }
            let pkg = arg
            if base == "uvx" || base == "pipx" {
                return pkg.contains("==") ? nil : pkg
            }
            // npm style: @scope/name@1.2.3 or name@1.2.3
            let body = pkg.hasPrefix("@") ? String(pkg.dropFirst()) : pkg
            guard let at = body.firstIndex(of: "@") else { return pkg }
            let version = body[body.index(after: at)...]
            return (version == "latest" || version == "next" || version.isEmpty) ? pkg : nil
        }
        return nil
    }
}
