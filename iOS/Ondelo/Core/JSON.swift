import Foundation

/// Null-safe navigation over a `JSONSerialization` tree, in the spirit of the
/// Kotlin parser's `o()` / `a()` / `s()` / `runs()` helpers: every step answers
/// rather than throws, so a renderer that drifts shape yields empty values
/// instead of taking a whole page down.
struct JSON {
    let raw: Any?

    init(_ raw: Any?) { self.raw = raw }

    init(data: Data) throws {
        raw = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    subscript(key: String) -> JSON {
        JSON((raw as? [String: Any])?[key])
    }

    subscript(index: Int) -> JSON {
        guard let array = raw as? [Any], array.indices.contains(index) else { return JSON(nil) }
        return JSON(array[index])
    }

    var array: [JSON] { (raw as? [Any])?.map(JSON.init) ?? [] }
    var object: [String: Any]? { raw as? [String: Any] }
    var string: String? {
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }
    var int: Int? {
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s) }
        return nil
    }
    var double: Double? {
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s) }
        return nil
    }
    var bool: Bool? { (raw as? NSNumber)?.boolValue }
    var exists: Bool { raw != nil && !(raw is NSNull) }

    /// Text of a YouTube "runs" object, or its `simpleText` form.
    var runs: String {
        let joined = self["runs"].array.compactMap { $0["text"].string }.joined()
        if !joined.isEmpty { return joined }
        return self["simpleText"].string ?? ""
    }

    /// Every object stored under [name] anywhere below this node, depth-first.
    func collect(_ name: String) -> [JSON] {
        var out: [JSON] = []
        func walk(_ node: Any?) {
            if let dict = node as? [String: Any] {
                if let hit = dict[name], hit is [String: Any] { out.append(JSON(hit)) }
                // Sorted for a stable order: renderers we care about live in
                // arrays (which keep order); this only fixes sibling keys.
                for key in dict.keys.sorted() { walk(dict[key]) }
            } else if let array = node as? [Any] {
                array.forEach(walk)
            }
        }
        walk(raw)
        return out
    }

    func first(_ name: String) -> JSON? { collect(name).first }

    /// First string value stored under [key] anywhere below this node.
    func findString(_ key: String) -> String? {
        if let dict = raw as? [String: Any] {
            if let s = dict[key] as? String { return s }
            for k in dict.keys.sorted() {
                if let found = JSON(dict[k]).findString(key) { return found }
            }
        } else if let array = raw as? [Any] {
            for item in array {
                if let found = JSON(item).findString(key) { return found }
            }
        }
        return nil
    }

    /// First array stored under [key] anywhere below this node.
    func findArray(_ key: String) -> [JSON]? {
        if let dict = raw as? [String: Any] {
            if let a = dict[key] as? [Any] { return a.map(JSON.init) }
            for k in dict.keys.sorted() {
                if let found = JSON(dict[k]).findArray(key) { return found }
            }
        } else if let array = raw as? [Any] {
            for item in array {
                if let found = JSON(item).findArray(key) { return found }
            }
        }
        return nil
    }

    /// Largest thumbnail URL from a `thumbnails` array (YouTube lists them small → large).
    var bestThumbnail: String? {
        array.last?["url"].string
    }

    /// Whether the last thumbnail is widescreen, the tell of a video upload.
    var isWidescreenThumbnail: Bool {
        guard let last = array.last, let w = last["width"].double, let h = last["height"].double, h > 0 else {
            return false
        }
        return abs(w / h - 1) > 0.1
    }
}

enum Artwork {
    /// Rewrites a googleusercontent / ggpht URL to ask for a [size]px square,
    /// so a list thumbnail can be reused full-size on Now Playing.
    static func url(_ raw: String?, size: Int) -> URL? {
        guard var s = raw, !s.isEmpty else { return nil }
        if s.hasPrefix("//") { s = "https:" + s }
        if s.contains("googleusercontent.com") || s.contains("ggpht.com") {
            if let range = s.range(of: #"=w\d+-h\d+.*$"#, options: .regularExpression) {
                s.replaceSubrange(range, with: "=w\(size)-h\(size)-l90-rj")
            } else if let range = s.range(of: #"=s\d+.*$"#, options: .regularExpression) {
                s.replaceSubrange(range, with: "=s\(size)")
            }
        } else if s.contains("i.ytimg.com") && size > 200 {
            s = s.replacingOccurrences(of: #"/(default|mqdefault|hqdefault|sddefault)\.jpg"#,
                                       with: "/hqdefault.jpg", options: .regularExpression)
        }
        return URL(string: s)
    }
}
