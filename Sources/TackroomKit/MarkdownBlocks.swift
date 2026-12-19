import Foundation

/// One block of a Markdown text as a reader sees it: a heading, a paragraph
/// (its wrapped source lines joined back into one), a list item, a quote, a
/// code block, a table or a rule. Inline syntax (`code`, **bold**, links) is
/// left in `text` for the renderer.
public struct MarkdownBlock: Equatable, Sendable {
    public enum Marker: Equatable, Sendable {
        case bullet
        case number(String)
        case task(done: Bool)
        /// A later paragraph of the item above, set under its text.
        case none
    }

    public enum Alignment: Equatable, Sendable { case leading, center, trailing }

    public enum Kind: Equatable, Sendable {
        case heading(level: Int)
        case paragraph
        case item(depth: Int, marker: Marker)
        case quote
        case code(language: String)
        case table(header: [String], alignments: [Alignment], rows: [[String]])
        case rule
    }

    public var kind: Kind
    /// Inline Markdown; for code, the code itself; empty for tables and rules.
    public var text: String
    /// The first and last source line, counted from 0 in the lines parsed.
    public var start: Int
    public var end: Int
    /// A blank line came before it (a list item after one starts a looser list).
    public var afterBlank: Bool

    public init(kind: Kind, text: String, start: Int, end: Int, afterBlank: Bool = false) {
        self.kind = kind
        self.text = text
        self.start = start
        self.end = end
        self.afterBlank = afterBlank
    }
}

public enum MarkdownBlocks {
    /// Splits Markdown lines into blocks. Lines a writer wrapped by hand are
    /// joined into one paragraph, the way every Markdown reader shows them.
    public static func parse(_ lines: [String]) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var i = 0
        var blank = false
        /// The item a following indented paragraph belongs to.
        var listDepth: Int?

        func add(_ block: MarkdownBlock) {
            var b = block
            b.afterBlank = blank && !out.isEmpty
            out.append(b)
            blank = false
        }

        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            let indent = indentWidth(line)

            if t.isEmpty {
                blank = true
                i += 1
                continue
            }

            // Fenced code: ``` or ~~~, closed by the same fence or the end of the text.
            if let fence = fenceOpening(t) {
                let s = i
                var code: [String] = []
                i += 1
                while i < lines.count {
                    let c = lines[i].trimmingCharacters(in: .whitespaces)
                    if c.hasPrefix(fence.marker), c.allSatisfy({ $0 == fence.marker.first }) { break }
                    code.append(dropIndent(lines[i], upTo: indent))
                    i += 1
                }
                let end = min(i, lines.count - 1)
                add(MarkdownBlock(kind: .code(language: fence.language), text: code.joined(separator: "\n"), start: s, end: end))
                i += 1
                continue
            }

            if let level = headingLevel(t) {
                let text = t.dropFirst(level).trimmingCharacters(in: .whitespaces)
                add(MarkdownBlock(kind: .heading(level: level), text: stripClosingHashes(text), start: i, end: i))
                listDepth = nil
                i += 1
                continue
            }

            if isRule(t) {
                add(MarkdownBlock(kind: .rule, text: "", start: i, end: i))
                listDepth = nil
                i += 1
                continue
            }

            if i + 1 < lines.count, t.contains("|"), let alignments = delimiterRow(lines[i + 1]) {
                let header = cells(t)
                let columns = header.count
                let s = i
                // 先計算表格規模，再補空格，避免少量文字展開成大量 TextKit 方格。
                let maxCells = 2048
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let r = lines[i].trimmingCharacters(in: .whitespaces)
                    if r.isEmpty || !r.contains("|") { break }
                    if (i - s) * columns <= maxCells { rows.append(pad(cells(r), to: columns)) }
                    i += 1
                }
                if (i - s - 1) * columns > maxCells || columns > 16 || header.count != alignments.count {
                    add(MarkdownBlock(kind: .code(language: ""), text: lines[s..<i].joined(separator: "\n"), start: s, end: i - 1))
                } else {
                    add(MarkdownBlock(kind: .table(header: header, alignments: alignments, rows: rows),
                                      text: "", start: s, end: i - 1))
                }
                listDepth = nil
                continue
            }

            if t.hasPrefix(">") {
                let s = i
                var parts: [String] = []
                while i < lines.count {
                    let q = lines[i].trimmingCharacters(in: .whitespaces)
                    guard q.hasPrefix(">") else {
                        // A plain line straight after a quote line carries on the quote.
                        if !q.isEmpty, !parts.isEmpty, !startsBlock(q), listItem(q) == nil { parts.append(q); i += 1; continue }
                        break
                    }
                    let body = q.dropFirst().trimmingCharacters(in: .whitespaces)
                    if body.isEmpty { break }
                    parts.append(body)
                    i += 1
                }
                if parts.isEmpty { i += 1; blank = true; continue }
                add(MarkdownBlock(kind: .quote, text: joinLines(parts), start: s, end: i - 1))
                listDepth = nil
                continue
            }

            if let item = listItem(line) {
                let s = i
                var parts = [item.text]
                i += 1
                // Its wrapped lines: anything that does not start a block of its own.
                while i < lines.count {
                    let next = lines[i]
                    let n = next.trimmingCharacters(in: .whitespaces)
                    if n.isEmpty || startsBlock(n) || listItem(next) != nil { break }
                    parts.append(n)
                    i += 1
                }
                let depth = min(indent / 2, 6)
                add(MarkdownBlock(kind: .item(depth: depth, marker: item.marker), text: joinLines(parts), start: s, end: i - 1))
                listDepth = depth
                continue
            }

            // A paragraph: this line and the ones a writer wrapped after it.
            let s = i
            var parts = [t]
            i += 1
            while i < lines.count {
                let n = lines[i].trimmingCharacters(in: .whitespaces)
                if n.isEmpty { break }
                // Setext heading: a line of = or - under the text.
                if n.allSatisfy({ $0 == "=" }) || n.allSatisfy({ $0 == "-" }) {
                    let level = n.first == "=" ? 1 : 2
                    i += 1
                    add(MarkdownBlock(kind: .heading(level: level), text: joinLines(parts), start: s, end: i - 1))
                    listDepth = nil
                    parts = []
                    break
                }
                if startsBlock(n) || listItem(lines[i]) != nil { break }
                if hardBreak(lines[i - 1]) { parts[parts.count - 1] = trimBreak(lines[i - 1]) + "\n" }
                parts.append(n)
                i += 1
            }
            guard !parts.isEmpty else { continue }
            // Indented under a list after a blank line: a later paragraph of that item.
            if let depth = listDepth, indent >= 2, blank {
                add(MarkdownBlock(kind: .item(depth: min(depth, max(0, (indent - 2) / 2)), marker: .none),
                                  text: joinLines(parts), start: s, end: i - 1))
            } else {
                add(MarkdownBlock(kind: .paragraph, text: joinLines(parts), start: s, end: i - 1))
                listDepth = nil
            }
        }
        return out
    }

    // MARK: Joining wrapped lines

    /// Joins lines a writer wrapped: a space between words, none between two
    /// Chinese or Japanese characters (or their punctuation).
    public static func joinLines(_ parts: [String]) -> String {
        var out = ""
        for part in parts {
            guard !out.isEmpty else { out = part; continue }
            if out.hasSuffix("\n") { out += part; continue }
            let a = out.unicodeScalars.last, b = part.unicodeScalars.first
            out += (a.map(isWide) == true && b.map(isWide) == true) ? part : " " + part
        }
        return out
    }

    /// Chinese, Japanese and Korean characters and their full-width punctuation.
    static func isWide(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x1100...0x11FF, 0x2E80...0x303F, 0x3040...0x30FF, 0x3100...0x31FF, 0x3200...0x9FFF,
             0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }

    // MARK: Recognizing lines

    /// Whether a (trimmed) line starts a block other than a paragraph.
    static func startsBlock(_ t: String) -> Bool {
        fenceOpening(t) != nil || headingLevel(t) != nil || t.hasPrefix(">") || isRule(t)
            || (t.hasPrefix("|") && t.dropFirst().contains("|"))
    }

    static func indentWidth(_ line: String) -> Int {
        var n = 0
        for c in line {
            if c == " " { n += 1 } else if c == "\t" { n += 4 } else { break }
        }
        return n
    }

    private static func dropIndent(_ line: String, upTo n: Int) -> String {
        var dropped = 0
        var rest = Substring(line)
        while dropped < n, let c = rest.first, c == " " {
            rest = rest.dropFirst()
            dropped += 1
        }
        return String(rest)
    }

    static func fenceOpening(_ t: String) -> (marker: String, language: String)? {
        for f in ["```", "~~~"] where t.hasPrefix(f) {
            let marker = String(t.prefix(while: { $0 == f.first }))
            let info = t.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            // ```js is a fence; ```foo``` on one line is inline code.
            if info.contains(f.first!) { return nil }
            let language = info.split(separator: " ").first.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "{}.")) } ?? ""
            return (marker, language)
        }
        return nil
    }

    static func headingLevel(_ t: String) -> Int? {
        let hashes = t.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = t.dropFirst(hashes)
        // 「#tag」 is not a heading; 「#」 alone is an empty one.
        return rest.isEmpty || rest.first == " " || rest.first == "\t" ? hashes : nil
    }

    private static func stripClosingHashes(_ s: String) -> String {
        guard s.hasSuffix("#") else { return s }
        let trimmed = s.replacingOccurrences(of: #"\s+#+$"#, with: "", options: .regularExpression)
        return trimmed.allSatisfy({ $0 == "#" }) ? "" : trimmed
    }

    static func isRule(_ t: String) -> Bool {
        let c = t.filter { $0 != " " }
        guard c.count >= 3, let f = c.first, "-*_".contains(f) else { return false }
        return c.allSatisfy { $0 == f }
    }

    struct Item { var marker: MarkdownBlock.Marker; var text: String }

    static func listItem(_ line: String) -> Item? {
        let t = line.trimmingCharacters(in: .whitespaces)
        var marker: MarkdownBlock.Marker
        var rest: Substring
        if let f = t.first, "-*+".contains(f), t.dropFirst().first == " " || t.count == 1 {
            // 「***」 or 「- - -」 is a rule.
            if isRule(t) { return nil }
            marker = .bullet
            rest = t.dropFirst()
        } else {
            let digits = t.prefix(while: \.isNumber)
            guard !digits.isEmpty, digits.count <= 9 else { return nil }
            let after = t.dropFirst(digits.count)
            guard let p = after.first, p == "." || p == ")", after.dropFirst().first == " " || after.count == 1 else { return nil }
            marker = .number(digits + ".")
            rest = after.dropFirst()
        }
        var text = rest.trimmingCharacters(in: .whitespaces)
        for (box, done) in [("[ ]", false), ("[x]", true), ("[X]", true)] where text.hasPrefix(box) {
            let after = text.dropFirst(box.count)
            if after.isEmpty || after.first == " " {
                marker = .task(done: done)
                text = after.trimmingCharacters(in: .whitespaces)
            }
        }
        return Item(marker: marker, text: text)
    }

    private static func hardBreak(_ line: String) -> Bool {
        line.hasSuffix("  ") || line.hasSuffix("\\")
    }

    private static func trimBreak(_ line: String) -> String {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("\\") { t.removeLast() }
        return t
    }

    // MARK: Tables

    /// The `| --- | :-: |` row under a table's header, as the columns' alignments.
    static func delimiterRow(_ line: String) -> [MarkdownBlock.Alignment]? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.allSatisfy({ "|-: ".contains($0) }) else { return nil }
        let parts = cells(t)
        guard !parts.isEmpty, t.contains("|") || parts.count > 1 else { return nil }
        var out: [MarkdownBlock.Alignment] = []
        for p in parts {
            let c = p.trimmingCharacters(in: .whitespaces)
            guard c.contains("-"), c.filter({ $0 == "-" }).count >= 1 else { return nil }
            let left = c.hasPrefix(":"), right = c.hasSuffix(":")
            out.append(left && right ? .center : right ? .trailing : .leading)
        }
        return out
    }

    /// A table row's cells: split at each `|` that is not escaped or inside `code`.
    static func cells(_ row: String) -> [String] {
        var t = row.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        var out: [String] = []
        var cell = ""
        var inCode = false
        var escaped = false
        for c in t {
            if escaped { cell.append(c); escaped = false; continue }
            if c == "\\" { escaped = true; cell.append(c); continue }
            if c == "`" { inCode.toggle() }
            if c == "|" && !inCode {
                out.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(c)
            }
        }
        out.append(cell.trimmingCharacters(in: .whitespaces))
        // 「\|」 inside a cell is a plain bar.
        return out.map { $0.replacingOccurrences(of: "\\|", with: "|") }
    }

    private static func pad<T>(_ a: [T], to n: Int, with fill: T) -> [T] {
        a.count >= n ? Array(a.prefix(n)) : a + Array(repeating: fill, count: n - a.count)
    }

    private static func pad(_ a: [String], to n: Int) -> [String] { pad(a, to: n, with: "") }

    // MARK: Anchors

    /// The id GitHub gives a heading, for `[see](#the-heading)` links.
    public static func slug(_ heading: String) -> String {
        var out = ""
        for ch in heading.lowercased() {
            if ch == " " || ch == "-" { out.append("-") }
            else if ch.isLetter || ch.isNumber || ch == "_" { out.append(ch) }
        }
        return out
    }
}
