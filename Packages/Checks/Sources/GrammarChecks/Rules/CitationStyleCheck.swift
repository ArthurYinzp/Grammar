import Foundation
import GrammarCore

/// The referencing styles Grammar knows. Cardiff Harvard is Cardiff University's Harvard: "(Smith 2020, p. 5)" in the
/// text and "Smith, J. 2020. Title…" in the reference list (year without brackets).
public enum CitationStyle: String, CaseIterable, Hashable, Sendable, Codable {
    case apa, mla, chicago, harvard, cardiffHarvard

    public var title: String {
        switch self {
        case .apa: "APA 7"
        case .mla: "MLA 9"
        case .chicago: "Chicago (author-date)"
        case .harvard: "Harvard"
        case .cardiffHarvard: "Cardiff Harvard"
        }
    }

    /// Author-date styles put a comma between author and year in brackets (APA only).
    var commaBeforeYear: Bool { self == .apa }
    /// "&" between two authors in brackets (APA), "and" otherwise.
    var ampersandInBrackets: Bool { self == .apa }
    /// The year in brackets in a reference list entry: APA "Smith, J. (2020)." and Chicago/Harvard; Cardiff
    /// Harvard writes "Smith, J. 2020."
    var bracketedYearInList: Bool? {
        switch self {
        case .apa: true
        case .cardiffHarvard: false
        default: nil
        }
    }
}

/// One citation in the text.
public struct InTextCitation: Equatable, Sendable {
    public enum Form: String, Sendable { case parenthetical, narrative, mla, numeric }
    public var range: NSRange
    public var form: Form
    /// First author's surname ("Smith"), or the number for numeric citations.
    public var author: String
    public var year: String?
    public var commaBeforeYear: Bool
    public var ampersand: Bool
}

/// One entry of the reference list.
public struct ReferenceEntry: Equatable, Sendable {
    public var range: NSRange
    public var author: String
    public var year: String?
    public var bracketedYear: Bool
}

/// Citation style, offline: in-text citations and the reference list, their consistency with the chosen style (or,
/// with none chosen, with the style most of the text uses), and whether they match each other.
public struct CitationStyleCheck: Check {
    public init() {}

    public var descriptor: CheckDescriptor {
        CheckDescriptor(id: .citations, output: .both, scope: .document, trigger: .asYouType, engine: .rules,
                        privacy: .staysOnMac, priority: 7)
    }

    static let name = "[\\p{Lu}][\\p{L}'’\\-]+"
    static let authors = "(\(name))((?: et al\\.)|(?:,? (?:and|&) \(name)))?"
    static let year = "((?:1[5-9]|20)\\d{2}[a-z]?|n\\.d\\.)"
    /// "(June 2020)" is a date, not an author and a year.
    static let notAuthors: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november",
        "december", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "spring", "summer", "autumn", "winter",
    ]
    static let parenthetical = try! NSRegularExpression(pattern: "\\(\(authors)(,?) \(year)(?:,? (?:pp?\\. ?)?[\\d\\-–]+)?\\)")
    static let narrative = try! NSRegularExpression(pattern: "\(authors) \\(\(year)(?:,? (?:pp?\\. ?)?[\\d\\-–]+)?\\)")
    static let mla = try! NSRegularExpression(pattern: "\\((\(name))(?: et al\\.)? (\\d{1,3}(?:[\\-–]\\d{1,3})?)\\)")
    static let numeric = try! NSRegularExpression(pattern: "\\[(\\d{1,3}(?:[,–\\-] ?\\d{1,3})*)\\]")
    static let heading = try! NSRegularExpression(
        pattern: "^[ \\t]*(references|reference list|bibliography|works cited|list of references)[ \\t]*:?[ \\t]*$",
        options: [.caseInsensitive, .anchorsMatchLines])

    public func run(_ input: CheckInput) async throws -> CheckOutput {
        let ns = input.text as NSString
        let protected = input.protected
        let (body, list) = Self.split(input.text)
        let cites = Self.citations(in: input.text, before: body).filter { !ProtectedTokens.touches($0.range, protected) }
        let entries = Self.entries(in: input.text, list: list)
        let style = input.context.citationStyle ?? Self.dominantStyle(cites, entries)
        var findings: [Finding] = []
        if let style {
            findings = Self.findings(cites, entries, style: style, in: ns, explicit: input.context.citationStyle != nil)
                .filter { !ProtectedTokens.touches($0.edit.range, protected) }
        }
        let insight = input.insights ? Self.insight(cites, entries, style: style) : Insight(check: .citations)
        return CheckOutput(findings: findings, insights: insight.isEmpty ? [] : [insight], covered: Paragraphs.ranges(in: input.text))
    }

    /// The text before the reference list heading, and the list after it (nil without a heading).
    public static func split(_ text: String) -> (body: Int, list: NSRange?) {
        let ns = text as NSString
        guard let m = heading.matches(in: text, range: NSRange(location: 0, length: ns.length)).last else {
            return (ns.length, nil)
        }
        let start = NSMaxRange(m.range)
        return (m.range.location, NSRange(location: start, length: ns.length - start))
    }

    public static func citations(in text: String, before end: Int) -> [InTextCitation] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: end)
        var out: [InTextCitation] = []
        func taken(_ r: NSRange) -> Bool { out.contains { NSIntersectionRange($0.range, r).length > 0 } }
        for m in parenthetical.matches(in: text, range: all) {
            let second = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))
            out.append(InTextCitation(range: m.range, form: .parenthetical, author: ns.substring(with: m.range(at: 1)),
                                      year: ns.substring(with: m.range(at: 4)), commaBeforeYear: m.range(at: 3).length > 0,
                                      ampersand: second.contains("&")))
        }
        for m in narrative.matches(in: text, range: all) where !taken(m.range) {
            out.append(InTextCitation(range: m.range, form: .narrative, author: ns.substring(with: m.range(at: 1)),
                                      year: ns.substring(with: m.range(at: 3)), commaBeforeYear: false, ampersand: false))
        }
        for m in mla.matches(in: text, range: all) where !taken(m.range) {
            out.append(InTextCitation(range: m.range, form: .mla, author: ns.substring(with: m.range(at: 1)), year: nil,
                                      commaBeforeYear: false, ampersand: false))
        }
        for m in numeric.matches(in: text, range: all) where !taken(m.range) {
            out.append(InTextCitation(range: m.range, form: .numeric, author: ns.substring(with: m.range(at: 1)), year: nil,
                                      commaBeforeYear: false, ampersand: false))
        }
        return out.filter { !notAuthors.contains($0.author.lowercased()) }
            .sorted { $0.range.location < $1.range.location }
    }

    static let entryYear = try! NSRegularExpression(pattern: "(\\()?\\b((?:1[5-9]|20)\\d{2}[a-z]?|n\\.d\\.)(\\))?")

    public static func entries(in text: String, list: NSRange?) -> [ReferenceEntry] {
        guard let list else { return [] }
        let ns = text as NSString
        var out: [ReferenceEntry] = []
        ns.enumerateSubstrings(in: list, options: [.byParagraphs]) { sub, r, _, _ in
            guard let sub, !sub.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            let author = String(sub.trimmingCharacters(in: .whitespaces).prefix { $0 != "," && $0 != "." && $0 != " " })
            let local = sub as NSString
            let y = entryYear.firstMatch(in: sub, range: NSRange(location: 0, length: local.length))
            let year = y.map { local.substring(with: $0.range(at: 2)) }
            let bracketed = y.map { $0.range(at: 1).length > 0 && $0.range(at: 3).length > 0 } ?? false
            out.append(ReferenceEntry(range: r, author: author, year: year, bracketedYear: bracketed))
        }
        return out
    }

    /// The style most citations follow, when it is clear: three citations or more, two thirds agreeing.
    public static func dominantStyle(_ cites: [InTextCitation], _ entries: [ReferenceEntry]) -> CitationStyle? {
        let dated = cites.filter { $0.form == .parenthetical }
        if cites.filter({ $0.form == .mla }).count >= 3, dated.isEmpty { return .mla }
        guard dated.count >= 3 else { return nil }
        let comma = dated.filter(\.commaBeforeYear).count
        if comma * 3 >= dated.count * 2 { return .apa }
        if (dated.count - comma) * 3 >= dated.count * 2 {
            let unbracketed = entries.filter { $0.year != nil && !$0.bracketedYear }.count
            return entries.isEmpty || unbracketed * 2 >= entries.count ? .cardiffHarvard : .harvard
        }
        return nil
    }

    static func findings(_ cites: [InTextCitation], _ entries: [ReferenceEntry], style: CitationStyle, in ns: NSString,
                         explicit: Bool) -> [Finding] {
        var out: [Finding] = []
        let styleName = style.title
        for c in cites where c.form == .parenthetical && style != .mla {
            let s = ns.substring(with: c.range) as NSString
            // The comma between the author(s) and the year.
            let authorEnd = s.range(of: " " + (c.year ?? "")).location
            guard authorEnd != NSNotFound else { continue }
            if c.commaBeforeYear != style.commaBeforeYear {
                if c.commaBeforeYear {
                    let r = NSRange(location: c.range.location + authorEnd - 1, length: 2)
                    out.append(Finding(edit: Edit(range: r, original: ", ", replacement: " "), category: .citation,
                                       reason: String(localized: "\(styleName): no comma between author and year."), check: .citations))
                } else {
                    let r = NSRange(location: c.range.location + authorEnd, length: 1)
                    out.append(Finding(edit: Edit(range: r, original: " ", replacement: ", "), category: .citation,
                                       reason: String(localized: "\(styleName): a comma between author and year."), check: .citations))
                }
            }
            if explicit || style == .apa || style == .cardiffHarvard {
                let amp = s.range(of: " & "), and = s.range(of: " and ")
                if style.ampersandInBrackets, and.location != NSNotFound, and.location < authorEnd {
                    out.append(Finding(edit: Edit(range: NSRange(location: c.range.location + and.location, length: 5),
                                                  original: " and ", replacement: " & "), category: .citation,
                                       reason: String(localized: "\(styleName): “&” between authors in brackets."), check: .citations))
                } else if !style.ampersandInBrackets, amp.location != NSNotFound, amp.location < authorEnd {
                    out.append(Finding(edit: Edit(range: NSRange(location: c.range.location + amp.location, length: 3),
                                                  original: " & ", replacement: " and "), category: .citation,
                                       reason: String(localized: "\(styleName): “and” between authors."), check: .citations))
                }
            }
        }
        if let bracketed = style.bracketedYearInList {
            for e in entries {
                guard let year = e.year, e.bracketedYear != bracketed else { continue }
                let s = ns.substring(with: e.range) as NSString
                let pattern = bracketed ? " \(year)" : "(\(year))"
                let r = s.range(of: pattern)
                guard r.location != NSNotFound else { continue }
                let range = NSRange(location: e.range.location + r.location, length: r.length)
                out.append(Finding(edit: Edit(range: range, original: pattern, replacement: bracketed ? " (\(year))" : year),
                                   category: .citation,
                                   reason: bracketed ? String(localized: "\(styleName): the year in brackets in the reference list.")
                                       : String(localized: "\(styleName): the year without brackets in the reference list."),
                                   check: .citations))
            }
        }
        return out
    }

    /// Citations without an entry, entries never cited, a list out of alphabetical order, and the score: the share
    /// of dated citations that match an entry.
    static func insight(_ cites: [InTextCitation], _ entries: [ReferenceEntry], style: CitationStyle?) -> Insight {
        guard !cites.isEmpty || !entries.isEmpty else { return Insight(check: .citations) }
        func key(_ s: String, _ y: String?) -> String { s.lowercased() + "|" + (y ?? "") }
        let listed = Set(entries.map { key($0.author, $0.year) })
        let listedAuthors = Set(entries.map { $0.author.lowercased() })
        var highlights: [Insight.Highlight] = []
        let dated = cites.filter { $0.form == .parenthetical || $0.form == .narrative || $0.form == .mla }
        var matched = 0
        if !entries.isEmpty {
            for c in dated {
                let ok = c.year == nil ? listedAuthors.contains(c.author.lowercased()) : listed.contains(key(c.author, c.year))
                if ok { matched += 1 } else {
                    highlights.append(.init(range: c.range, kind: "missing-reference", note: String(localized: "No entry in the reference list for \(c.author) \(c.year ?? "").")))
                }
            }
            let cited = Set(dated.map { key($0.author, $0.year) })
            let citedAuthors = Set(dated.map { $0.author.lowercased() })
            for e in entries where !(cited.contains(key(e.author, e.year)) || (e.year == nil && citedAuthors.contains(e.author.lowercased()))) {
                if dated.contains(where: { $0.year == nil && $0.author.lowercased() == e.author.lowercased() }) { continue }
                highlights.append(.init(range: e.range, kind: "uncited", note: String(localized: "Not cited in the text.")))
            }
            let names = entries.map { $0.author.lowercased() }
            if style != nil, names != names.sorted() {
                highlights.append(.init(range: entries[0].range, kind: "order", note: String(localized: "The reference list isn't in alphabetical order.")))
            }
        }
        var scores: [Insight.Score] = []
        if !entries.isEmpty, !dated.isEmpty {
            scores.append(.init(id: "citations", name: String(localized: "Citations"), value: (Double(matched) / Double(dated.count) * 100).rounded(),
                                detail: String(localized: "\(matched) of \(dated.count) citations have a reference list entry")
                                    + (style.map { " · \($0.title)" } ?? "")))
        }
        return Insight(check: .citations, scores: scores, labels: style.map { [.init(name: $0.title, weight: 1)] } ?? [],
                       highlights: highlights.sorted { $0.range.location < $1.range.location })
    }
}
