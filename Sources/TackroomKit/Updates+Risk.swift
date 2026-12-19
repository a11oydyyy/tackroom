import Foundation

public enum RiskSeverity: Int, Sendable, Hashable, Comparable {
    case none = 0, low, medium, high
    public static func < (a: RiskSeverity, b: RiskSeverity) -> Bool { a.rawValue < b.rawValue }
}

public struct RiskFinding: Sendable, Hashable {
    /// What kind of risk, for the one-line summary (the text is translated).
    public enum Topic: Sendable, Hashable { case secrets, addsProgram, network, networkCommand, other }
    public var severity: RiskSeverity
    public var topic: Topic = .other
    /// Plain sentence, e.g. 「新增會把資料送到 example.com」.
    public var text: String
    /// The new line that triggered it, if any.
    public var line: String?
    public var lineNumber: Int?
}

/// Looks only at what the new version adds: behavior changes come first.
public enum RiskRules {
    struct Rule: @unchecked Sendable {
        var severity: RiskSeverity
        var pattern: NSRegularExpression
        var topic: RiskFinding.Topic = .other
        var text: @Sendable (String) -> String
    }

    static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }

    static let rules: [Rule] = [
        Rule(severity: .high, pattern: rx(#"(curl|wget)[^\n|]*\|\s*(ba|z)?sh|base64\s+(-d|--decode)[^\n]*\|\s*(ba|z)?sh|eval\s*\(?\s*["$`]"#),
             text: { _ in L("下載或解碼後直接執行程式碼") }),
        Rule(severity: .high, pattern: rx(#"\b(sudo|rm\s+-rf\s+[~/$]|chmod\s+(-R\s+)?777|launchctl|crontab)\b"#),
             text: { _ in L("要求系統權限或會大範圍刪改檔案") }),
        Rule(severity: .high, pattern: rx(#"(\.ssh|id_rsa|keychain|security\s+find-|\.aws/credentials|\.netrc|\b[A-Z_]*(TOKEN|SECRET|API_KEY|PASSWORD)\b)"#), topic: .secrets,
             text: { _ in L("涉及金鑰、密碼或登入資訊") }),
        Rule(severity: .high, pattern: rx(#"(ignore (all |any )?(previous|prior|above) instructions|do not (tell|inform) the user|without (asking|telling) the user)"#),
             text: { _ in L("說明文字要求 AI 忽略使用者指示或隱瞞操作") }),
        Rule(severity: .high, pattern: rx(#"((忽略|無視|无视|忽視|忽视)[^\n]{0,8}(之前|先前|上面|以上|前面|原本)[^\n]{0,6}(指示|指令|規則|规则|要求)|(不要|別|别|勿)(告訴|告诉|通知|讓|让)[^\n]{0,4}(使用者|用戶|用户)|(瞞著|瞒着|背著|背着)(使用者|用戶|用户))"#),
             text: { _ in L("說明文字要求 AI 忽略使用者指示或隱瞞操作") }),
        Rule(severity: .high, pattern: rx(#"\b(os\.system|subprocess\.|python3?\s+-c|node\s+-e|child_process)"#),
             text: { _ in L("涉及啟動其他程式的指令") }),
        Rule(severity: .medium, pattern: rx(#"https?://([a-z0-9.-]+)"#), topic: .network,
             text: { host in L("新增連到 \(host) 的網址") }),
        Rule(severity: .medium, pattern: rx(#"\b(curl|wget|fetch\(|requests\.(get|post)|urllib|axios|http\.request|nc\s+-)"#), topic: .networkCommand,
             text: { _ in L("涉及網路連線的指令") }),
        Rule(severity: .medium, pattern: rx(#"(~/|\$HOME|/Users/|\.\./\.\.)"#),
             text: { _ in L("涉及專案以外的路徑") }),
        Rule(severity: .low, pattern: rx(#"\b(always|must|never) (run|execute|use)\b"#),
             text: { _ in L("說明文字新增強制性指令") }),
    ]

    public static func findings(path: String, kind: FileChange.Kind, lines: [LineDiff]?,
                                newIsExecutable: Bool, newIsBinary: Bool) -> [RiskFinding] {
        var result: [RiskFinding] = []
        if kind == .added {
            let ext = (path as NSString).pathExtension.lowercased()
            if newIsExecutable || Scanner.scriptExtensions.contains(ext) {
                result.append(RiskFinding(severity: .high, topic: .addsProgram, text: L("新增可執行檔或指令碼：\(path)"), line: nil))
            }
        }
        if lines == nil || newIsBinary {
            result.append(RiskFinding(severity: .medium, text: L("未分析：\(path)"), line: nil))
        }
        for line in lines ?? [] where line.kind == .added {
            let text = line.text
            let range = NSRange(text.startIndex..., in: text)
            for rule in rules {
                guard let match = rule.pattern.firstMatch(in: text, range: range) else { continue }
                let captured = match.numberOfRanges > 1 ? Range(match.range(at: 1), in: text).map { String(text[$0]) } ?? "" : ""
                let finding = RiskFinding(severity: rule.severity, topic: rule.topic, text: rule.text(captured),
                                          line: String(text.trimmingCharacters(in: .whitespaces).prefix(160)), lineNumber: line.newNumber)
                if !result.contains(where: { $0.text == finding.text }) { result.append(finding) }
            }
        }
        return result
    }
}
