import Foundation

/// Fixed phrase → replacement rules on whole words, case-insensitive, keeping a capital first letter.
public struct PhraseRule: Hashable, Sendable {
    public var phrase: String
    public var replacement: String
    public var reason: String

    public init(_ phrase: String, _ replacement: String, _ reason: String) {
        self.phrase = phrase
        self.replacement = replacement
        self.reason = reason
    }

    private static let regexCacheLock = NSLock()
    nonisolated(unsafe) private static var regexCache: [String: NSRegularExpression] = [:]

    private static func regex(for phrase: String, caseSensitive: Bool) -> NSRegularExpression? {
        let key = (caseSensitive ? "1:" : "0:") + phrase
        regexCacheLock.lock()
        if let cached = regexCache[key] {
            regexCacheLock.unlock()
            return cached
        }
        regexCacheLock.unlock()
        let escaped = NSRegularExpression.escapedPattern(for: phrase).replacingOccurrences(of: " ", with: "\\s+")
        guard let re = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_\\-])\(escaped)(?![\\p{L}\\p{N}_\\-])",
                                                options: caseSensitive ? [] : [.caseInsensitive]) else { return nil }
        regexCacheLock.lock()
        if regexCache.count >= 512 { regexCache.removeAll() }
        regexCache[key] = re
        regexCacheLock.unlock()
        return re
    }

    /// Every match in `text`, with the replacement cased like the match.
    public func matches(in text: String, caseSensitive: Bool = false) -> [(range: NSRange, original: String, replacement: String)] {
        guard let re = Self.regex(for: phrase, caseSensitive: caseSensitive) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            let original = ns.substring(with: m.range)
            return (m.range, original, Self.cased(replacement, like: original))
        }
    }

    /// `replacement` with the first letter upper-cased when `original` starts with a capital (and isn't all caps
    /// of one letter), all caps when `original` is all caps.
    static func cased(_ replacement: String, like original: String) -> String {
        guard let first = original.first, first.isUppercase, let r = replacement.first else { return replacement }
        let letters = original.filter(\.isLetter)
        if letters.count > 1, letters == letters.uppercased() { return replacement.uppercased() }
        return r.uppercased() + replacement.dropFirst()
    }
}

extension PhraseRule: Codable {
    enum CodingKeys: String, CodingKey { case phrase, replacement, reason }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(String.self, forKey: .phrase), try c.decode(String.self, forKey: .replacement),
                  try c.decode(String.self, forKey: .reason))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(phrase, forKey: .phrase)
        try c.encode(replacement, forKey: .replacement)
        try c.encode(reason, forKey: .reason)
    }
}
