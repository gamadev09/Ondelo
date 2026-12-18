import Foundation

/// Translates or romanizes a whole lyric sheet with Google Translate's
/// public endpoint. Lines travel in batches separated by private-use markers
/// so one request carries many lines and they come back in order.
/// Port of the Kotlin `LyricsTranslation`.
actor LyricsTranslation {
    static let shared = LyricsTranslation()

    enum Mode: String, CaseIterable, Identifiable {
        case original = "Original"
        case translated = "Translated"
        case romanized = "Romanized"
        var id: String { rawValue }
    }

    enum Outcome {
        /// Line id → text.
        case done([Int: String], sourceLanguage: String)
        /// The lyrics are already in the target language (or already Latin script).
        case sameLanguage(String)
        case unavailable
    }

    private struct Key: Hashable {
        var videoId: String
        var target: String
        var mode: Mode
    }

    private var cache: [Key: Outcome] = [:]
    private static let endpoint = URL(string: "https://translate.googleapis.com/translate_a/single")!
    private static let maxBatchChars = 3500

    func run(_ mode: Mode, videoId: String, lines: [LyricLine], target: String) async -> Outcome {
        guard mode != .original else { return .unavailable }
        let key = Key(videoId: videoId, target: target, mode: mode)
        if let hit = cache[key] { return hit }
        let slots = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !slots.isEmpty else { return .unavailable }

        var batches: [[LyricLine]] = [[]]
        var length = 0
        for line in slots {
            if !batches[batches.count - 1].isEmpty, length + line.text.count + 8 > Self.maxBatchChars {
                batches.append([])
                length = 0
            }
            batches[batches.count - 1].append(line)
            length += line.text.count + 8
        }

        var texts: [Int: String] = [:]
        var languages: [String: Int] = [:]
        for batch in batches {
            guard let answer = await Self.request(batch, target: target, romanize: mode == .romanized) else {
                return .unavailable
            }
            for (line, text) in zip(batch, answer.parts) { texts[line.id] = text }
            languages[answer.source, default: 0] += batch.count
        }
        let source = languages.max { $0.value < $1.value }?.key ?? ""
        let outcome: Outcome
        if mode == .translated, Self.sameLanguage(source, target) {
            outcome = .sameLanguage(source)
        } else if mode == .romanized, texts.allSatisfy({ id, text in
            slots.first { $0.id == id }.map { Self.comparable($0.text) == Self.comparable(text) } ?? true
        }) {
            outcome = .sameLanguage(source)
        } else {
            outcome = .done(texts, sourceLanguage: source)
        }
        cache[key] = outcome
        return outcome
    }

    private static func marker(_ index: Int) -> String {
        "\u{E000}" + String(format: "%04d", index) + "\u{E001}"
    }

    private static func request(_ batch: [LyricLine], target: String, romanize: Bool)
        async -> (parts: [String], source: String)? {
        let payload = batch.enumerated().map { index, line in
            (index > 0 ? "\n\(marker(index))\n" : "") + line.text
        }.joined()
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let form: [(String, String)] = [("client", "dict-chrome-ex"), ("sl", "auto"), ("tl", target),
                                        ("dt", romanize ? "rm" : "t"), ("q", payload)]
        request.httpBody = form.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        guard let (data, _) = try? await LyricsHTTP.session.data(for: request),
              let root = try? JSON(data: data) else { return nil }
        let field = romanize ? 3 : 0
        let body = root[0].array.map { $0[field].string ?? "" }.joined()
        let source = root[2].string ?? ""
        let parts = split(body)
        guard parts.count == batch.count, !parts.contains(where: \.isEmpty) else { return nil }
        return (parts, source)
    }

    static func split(_ body: String) -> [String] {
        body.replacingOccurrences(of: "\u{E000}[^\u{E000}\u{E001}]*[\u{E000}\u{E001}]", with: "\u{1}",
                                  options: .regularExpression)
            .components(separatedBy: "\u{1}")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func sameLanguage(_ a: String, _ b: String) -> Bool {
        func base(_ tag: String) -> String {
            let lower = tag.lowercased().replacingOccurrences(of: "_", with: "-")
            if lower.hasPrefix("zh") { return lower.contains("tw") || lower.contains("hant") ? "zh-tw" : "zh-cn" }
            if lower == "iw" { return "he" }
            return String(lower.split(separator: "-").first ?? "")
        }
        return !a.isEmpty && base(a) == base(b)
    }

    private static func comparable(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

/// Target languages offered for translation (Google codes, native names).
enum TranslationLanguages {
    static let all: [(code: String, name: String)] = [
        ("en", "English"), ("es", "Español"), ("pt", "Português"), ("fr", "Français"), ("de", "Deutsch"),
        ("it", "Italiano"), ("nl", "Nederlands"), ("pl", "Polski"), ("ru", "Русский"), ("uk", "Українська"),
        ("tr", "Türkçe"), ("ar", "العربية"), ("he", "עברית"), ("hi", "हिन्दी"), ("bn", "বাংলা"), ("id", "Bahasa Indonesia"),
        ("ms", "Bahasa Melayu"), ("vi", "Tiếng Việt"), ("th", "ไทย"), ("tl", "Filipino"), ("ja", "日本語"), ("ko", "한국어"),
        ("zh-CN", "简体中文"), ("zh-TW", "繁體中文"), ("sv", "Svenska"), ("no", "Norsk"), ("da", "Dansk"), ("fi", "Suomi"),
        ("el", "Ελληνικά"), ("cs", "Čeština"), ("ro", "Română"), ("hu", "Magyar"), ("ca", "Català"), ("fa", "فارسی"),
    ]

    /// The device language when it's offered, else English.
    static var deviceDefault: String {
        let preferred = Locale.preferredLanguages.first ?? "en"
        if preferred.hasPrefix("zh") { return preferred.contains("Hant") || preferred.contains("TW") ? "zh-TW" : "zh-CN" }
        let base = String(preferred.split(separator: "-").first ?? "en")
        return all.contains { $0.code == base } ? base : "en"
    }

    static func name(_ code: String) -> String { all.first { $0.code == code }?.name ?? code }
}
