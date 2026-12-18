import Foundation

// MARK: - TTML

/// Apple-style TTML: `<p>` lines of timed `<span>`s, syllables glued until a
/// space, `ttm:role="x-bg"` background vocals, `ttm:agent` duet voices.
/// Port of the Kotlin `TtmlLyrics`.
enum TtmlLyrics {
    final class Node {
        let name: String
        let attributes: [String: String]
        var children: [Child] = []
        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }

        enum Child {
            case element(Node)
            case text(String)
        }

        func attribute(_ qualified: String) -> String? {
            if let value = attributes[qualified], !value.isEmpty { return value }
            let local = qualified.split(separator: ":").last.map(String.init) ?? qualified
            for (key, value) in attributes where key == local || key.hasSuffix(":" + local) {
                if !value.isEmpty { return value }
            }
            return nil
        }

        var localName: String { name.split(separator: ":").last.map(String.init) ?? name }

        var textContent: String {
            children.map {
                switch $0 {
                case .text(let text): return text
                case .element(let node): return node.textContent
                }
            }.joined()
        }

        func all(_ local: String) -> [Node] {
            var found: [Node] = []
            for case .element(let child) in children {
                if child.localName == local { found.append(child) }
                found += child.all(local)
            }
            return found
        }
    }

    private final class TreeBuilder: NSObject, XMLParserDelegate {
        let root = Node(name: "#root", attributes: [:])
        private var stack: [Node] = []

        override init() {
            super.init()
            stack = [root]
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let node = Node(name: qName ?? elementName, attributes: attributes)
            stack.last?.children.append(.element(node))
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if stack.count > 1 { stack.removeLast() }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.children.append(.text(string))
        }
    }

    static func tree(_ xml: String) -> Node? {
        guard let data = xml.data(using: .utf8) else { return nil }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        let builder = TreeBuilder()
        parser.delegate = builder
        return parser.parse() ? builder.root : nil
    }

    static func parse(_ ttml: String) -> [LyricLine] {
        guard let root = tree(ttml) else { return [] }
        var types: [String: String] = [:]
        for agent in root.all("agent") {
            if let id = agent.attribute("xml:id"), let type = agent.attribute("type") { types[id] = type }
        }
        var sung: [(LyricLine, String?)] = []
        for paragraph in root.all("p") {
            if let line = line(from: paragraph) { sung.append((line, paragraph.attribute("ttm:agent"))) }
        }
        sung.sort { ($0.0.timeMs ?? 0) < ($1.0.timeMs ?? 0) }
        let sides = lineAlignments(singers: sung.map(\.1), types: types)
        return sung.enumerated().map { index, pair in
            var line = pair.0
            line.alignment = sides[index]
            return line
        }.finalized()
    }

    private enum Piece {
        case text(String)
        case timed(String, Int, Int)
    }

    private static func line(from paragraph: Node) -> LyricLine? {
        var pieces: [Piece] = []
        var backing: [Piece] = []
        collect(paragraph, into: &pieces, backing: &backing)
        let words = merge(pieces)
        let backgroundWords = merge(backing)
        let background = backgroundWords.isEmpty ? nil
            : BackgroundVocal(text: backgroundWords.map(\.text).joined(separator: " "), words: backgroundWords)
        if words.isEmpty {
            let text = paragraph.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let begin = time(paragraph.attribute("begin")) else { return nil }
            let end = time(paragraph.attribute("end")).flatMap { $0 > begin ? $0 : nil }
            return LyricLine(timeMs: begin, text: text, sungUntilMs: end)
        }
        let begin = time(paragraph.attribute("begin")) ?? words[0].startMs
        return LyricLine(timeMs: min(begin, words[0].startMs), text: words.map(\.text).joined(separator: " "),
                         words: words, background: background)
    }

    /// Timed leaves go to the background list under an `x-bg` span, else to
    /// `out`; loose text (the spaces between syllables) always goes to `out`,
    /// which inside a background span *is* the background list.
    private static func collect(_ node: Node, into out: inout [Piece], backing: inout [Piece]) {
        for child in node.children {
            switch child {
            case .element(let element):
                let role = element.attribute("ttm:role")
                if role == "x-translation" || role == "x-roman" { continue }
                let isBacking = role == "x-bg"
                if let begin = time(element.attribute("begin")), let end = time(element.attribute("end")),
                   !hasTimedChild(element) {
                    let piece = Piece.timed(element.textContent, begin, end)
                    if isBacking { backing.append(piece) } else { out.append(piece) }
                } else if isBacking {
                    var sink: [Piece] = []
                    var nested: [Piece] = []
                    collect(element, into: &sink, backing: &nested)
                    backing += sink + nested
                } else {
                    collect(element, into: &out, backing: &backing)
                }
            case .text(let text):
                if !text.isEmpty { out.append(.text(text)) }
            }
        }
    }

    private static func hasTimedChild(_ node: Node) -> Bool {
        for case .element(let child) in node.children {
            if child.attribute("begin") != nil || hasTimedChild(child) { return true }
        }
        return false
    }

    private static func merge(_ pieces: [Piece]) -> [LyricWord] {
        var words: [LyricWord] = []
        var current = ""
        var syllables: [LyricSyllable] = []
        var start = 0
        var end = 0
        var timed = false

        func flush() {
            let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
            current = ""
            if !text.isEmpty, timed {
                words.append(LyricWord(startMs: start, endMs: end, text: text,
                                       syllables: LyricSyllable.normalized(syllables, length: text.count)))
            }
            syllables = []
            timed = false
        }

        for piece in pieces {
            switch piece {
            case .text(let text):
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { flush() } else if timed { current += text }
            case .timed(let text, let begin, let finish):
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                if text.first?.isWhitespace == true { flush() }
                if current.isEmpty { start = begin }
                let from = current.count
                current += text.trimmingCharacters(in: .whitespacesAndNewlines)
                syllables.append(LyricSyllable(startMs: begin, endMs: finish, startChar: from, endChar: current.count))
                end = finish
                timed = true
                if text.last?.isWhitespace == true { flush() }
            }
        }
        flush()
        return words
    }

    /// `12.345`, `1:02.5`, `0:01:02.500`, `1234ms`, `12.3s`.
    static func time(_ value: String?) -> Int? {
        guard var raw = value?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if raw.hasSuffix("ms") { return Double(raw.dropLast(2)).map { Int($0) } }
        if raw.hasSuffix("s") { raw.removeLast() }
        let parts = raw.split(separator: ":").map { Double($0) }
        guard !parts.contains(where: { $0 == nil }) else { return nil }
        let numbers = parts.compactMap { $0 }
        let seconds: Double
        switch numbers.count {
        case 1: seconds = numbers[0]
        case 2: seconds = numbers[0] * 60 + numbers[1]
        case 3: seconds = numbers[0] * 3600 + numbers[1] * 60 + numbers[2]
        default: return nil
        }
        return Int((seconds * 1000).rounded())
    }
}

// MARK: - LRC

enum EnhancedLrc {
    private static let lineRegex = try! NSRegularExpression(pattern: #"^\[(\d{1,3}):(\d{2})[.:](\d{2,3})\](.*)$"#)
    private static let wordRegex = try! NSRegularExpression(pattern: #"<(\d{1,3}):(\d{2})[.:](\d{2,3})>([^<]*)"#)

    /// Word-timed LRC (`[00:12.34]<00:12.34>Like <00:12.70>the`). Empty when
    /// the file has no word stamps.
    static func parse(_ lrc: String) -> [LyricLine] {
        struct Row { var time: Int; var words: [(Int, String)]; var plain: String }
        var rows: [Row] = []
        for raw in lrc.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let ns = line as NSString
            guard let match = lineRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let body = ns.substring(with: match.range(at: 4))
            let bodyNS = body as NSString
            let words = wordRegex.matches(in: body, range: NSRange(location: 0, length: bodyNS.length)).map { m in
                (stamp(bodyNS.substring(with: m.range(at: 1)), bodyNS.substring(with: m.range(at: 2)),
                       bodyNS.substring(with: m.range(at: 3))), bodyNS.substring(with: m.range(at: 4)))
            }
            rows.append(Row(time: stamp(ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)),
                                        ns.substring(with: match.range(at: 3))),
                            words: words, plain: body.trimmingCharacters(in: .whitespaces)))
        }
        rows.sort { $0.time < $1.time }
        guard rows.contains(where: { !$0.words.isEmpty }) else { return [] }
        var lines: [LyricLine] = []
        for (index, row) in rows.enumerated() {
            if row.words.isEmpty {
                let text = decodeEntities(row.plain)
                if !text.isEmpty { lines.append(LyricLine(timeMs: row.time, text: text)) }
                continue
            }
            let lineEnd = index + 1 < rows.count ? rows[index + 1].time : row.words.last!.0 + 800
            let runs = row.words.enumerated().map { i, word in
                TimedRun(startMs: word.0, endMs: i + 1 < row.words.count ? row.words[i + 1].0 : lineEnd,
                         raw: decodeEntities(word.1))
            }
            let words = wordsFromRuns(runs)
            guard let first = words.first else { continue }
            lines.append(LyricLine(timeMs: min(row.time, first.startMs), text: words.map(\.text).joined(separator: " "),
                                   words: words))
        }
        return lines.finalized()
    }

    private static func stamp(_ minutes: String, _ seconds: String, _ fraction: String) -> Int {
        let fractionMs = fraction.count == 3 ? Int(fraction) ?? 0 : (Int(fraction) ?? 0) * 10
        return (Int(minutes) ?? 0) * 60_000 + (Int(seconds) ?? 0) * 1000 + fractionMs
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = text
        for (pattern, radix) in [(#"&#x([0-9a-fA-F]+);"#, 16), (#"&#(\d+);"#, 10)] {
            let regex = try! NSRegularExpression(pattern: pattern)
            let ns = out as NSString
            var result = ""
            var last = 0
            for m in regex.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let code = UInt32(ns.substring(with: m.range(at: 1)), radix: radix).flatMap(Unicode.Scalar.init)
                result += code.map { String(Character($0)) } ?? ns.substring(with: m.range)
                last = m.range.location + m.range.length
            }
            result += ns.substring(from: last)
            out = result
        }
        return out.replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// Whatever a provider sends back: TTML, word LRC, line LRC or plain text,
/// possibly wrapped in JSON. Port of the Kotlin `ProviderLyrics`.
enum ProviderLyrics {
    static func parse(_ raw: String) -> [LyricLine]? {
        guard var content = unwrap(raw) else { return nil }
        if content.range(of: "&lt;tt", options: .caseInsensitive) != nil {
            content = content.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&amp;", with: "&")
        }
        let lines: [LyricLine]
        if content.range(of: #"<tt(\s|>)"#, options: [.regularExpression, .caseInsensitive]) != nil {
            lines = TtmlLyrics.parse(content)
        } else if content.trimmingCharacters(in: .whitespaces).hasPrefix("<") {
            lines = []
        } else {
            let enhanced = EnhancedLrc.parse(content)
            lines = enhanced.isEmpty ? LrcLib.parseLrc(content) : enhanced
        }
        return lines.contains { !$0.text.isEmpty } ? lines : nil
    }

    private static let contentKeys = ["ttml", "ttmlContent", "lyrics", "lrc", "content", "text", "plainLyrics",
                                      "syncedLyrics", "line", "lines", "lyric", "data", "result", "response"]

    static func unwrap(_ raw: String) -> String? {
        let value = raw.replacingOccurrences(of: "\u{FEFF}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        guard let data = value.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { return value }
        return extract(json)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    private static func extract(_ element: Any) -> String? {
        switch element {
        case let text as String:
            if let data = text.data(using: .utf8), let nested = try? JSONSerialization.jsonObject(with: data),
               nested is [String: Any] || nested is [Any] {
                return extract(nested)
            }
            return text
        case let array as [Any]:
            return array.compactMap(extract).joined(separator: "\n").nilIfEmpty
        case let object as [String: Any]:
            if object["isError"] as? Bool == true || object["ok"] as? Bool == false { return nil }
            if let error = object["error"], !(error is NSNull), (error as? Bool) != false, (error as? String) != "" { return nil }
            for key in contentKeys { if let value = object[key], let found = extract(value) { return found } }
            return nil
        default:
            return nil
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
