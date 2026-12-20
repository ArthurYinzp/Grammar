import Foundation

/// A work to cite, as the scholarly services return it (`GrammarServices`), formatted in any `CitationStyle`.
public struct CitationRecord: Equatable, Hashable, Sendable, Codable {
    public struct Person: Equatable, Hashable, Sendable, Codable {
        public var given: String
        public var family: String
        public init(given: String, family: String) {
            self.given = given
            self.family = family
        }

        /// "J. A."
        var initials: String {
            given.split { $0 == " " || $0 == "-" || $0 == "." }.compactMap(\.first).map { "\($0)." }.joined(separator: " ")
        }
    }

    public var authors: [Person]
    public var year: Int?
    public var title: String
    /// Journal or book series.
    public var container: String?
    public var volume: String?
    public var issue: String?
    public var pages: String?
    public var publisher: String?
    public var doi: String?
    public var url: String?
    /// The abstract, when the index has one (the similarity check compares against it).
    public var abstract: String?

    public init(authors: [Person], year: Int?, title: String, container: String? = nil, volume: String? = nil,
                issue: String? = nil, pages: String? = nil, publisher: String? = nil, doi: String? = nil, url: String? = nil,
                abstract: String? = nil) {
        self.abstract = abstract
        self.authors = authors
        self.year = year
        self.title = title
        self.container = container
        self.volume = volume
        self.issue = issue
        self.pages = pages
        self.publisher = publisher
        self.doi = doi
        self.url = url
    }
}

public enum CitationFormatter {
    /// The reference list entry.
    public static func reference(_ r: CitationRecord, style: CitationStyle) -> String {
        let y = r.year.map(String.init) ?? "n.d."
        let title = r.title.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let link = r.doi.map { "https://doi.org/\($0)" } ?? r.url
        var source = ""
        switch style {
        case .apa:
            source = [r.container, r.volume.map { v in v + (r.issue.map { "(\($0))" } ?? "") }, r.pages].compactMap { $0 }
                .joined(separator: ", ")
            return "\(names(r.authors, style)) (\(y)). \(title). " + (source.isEmpty ? "" : "\(source). ") + (link ?? "")
        case .mla:
            source = [r.container, r.volume.map { "vol. \($0)" }, r.issue.map { "no. \($0)" }, r.year.map(String.init),
                      r.pages.map { "pp. \($0)" }].compactMap { $0 }.joined(separator: ", ")
            return "\(names(r.authors, style)). “\(title).” " + (source.isEmpty ? "" : "\(source). ") + (link ?? "")
        case .chicago:
            source = [r.container, r.volume.map { v in v + (r.issue.map { " (\($0))" } ?? "") }].compactMap { $0 }
                .joined(separator: " ") + (r.pages.map { ": \($0)" } ?? "")
            return "\(names(r.authors, style)). \(y). “\(title).” " + (source.isEmpty ? "" : "\(source). ") + (link ?? "")
        case .harvard, .cardiffHarvard:
            source = [r.container, r.volume.map { v in v + (r.issue.map { "(\($0))" } ?? "") }, r.pages.map { "pp. \($0)" }]
                .compactMap { $0 }.joined(separator: ", ")
            let year = style == .cardiffHarvard ? "\(y)." : "(\(y))"
            return "\(names(r.authors, style)) \(year) \(title). " + (source.isEmpty ? "" : "\(source). ")
                + (link.map { style == .cardiffHarvard ? "Available at: \($0)" : $0 } ?? "")
        }
    }

    /// The in-text citation: "(Smith and Jones 2020)", "(Smith, 2020)", "(Smith 12)".
    public static func inText(_ r: CitationRecord, style: CitationStyle, page: String? = nil) -> String {
        let fam = r.authors.map(\.family)
        let joiner = style == .apa ? " & " : " and "
        let who: String
        switch fam.count {
        case 0: who = r.title.split(separator: " ").prefix(3).joined(separator: " ")
        case 1: who = fam[0]
        case 2: who = fam[0] + joiner + fam[1]
        default: who = fam[0] + " et al."
        }
        let y = r.year.map(String.init) ?? "n.d."
        switch style {
        case .apa: return "(\(who), \(y)" + (page.map { ", p. \($0)" } ?? "") + ")"
        case .mla: return "(\(who)" + (page.map { " \($0)" } ?? "") + ")"
        case .chicago: return "(\(who) \(y)" + (page.map { ", \($0)" } ?? "") + ")"
        case .harvard, .cardiffHarvard: return "(\(who) \(y)" + (page.map { ", p. \($0)" } ?? "") + ")"
        }
    }

    static func names(_ people: [CitationRecord.Person], _ style: CitationStyle) -> String {
        guard !people.isEmpty else { return "Anon." }
        switch style {
        case .apa:
            let list = people.prefix(20).map { "\($0.family), \($0.initials)" }
            return list.count == 1 ? list[0] : list.dropLast().joined(separator: ", ") + ", & " + list.last!
        case .mla:
            let first = "\(people[0].family), \(people[0].given)"
            if people.count == 1 { return first }
            if people.count == 2 { return "\(first), and \(people[1].given) \(people[1].family)" }
            return "\(first), et al"
        case .chicago:
            let first = "\(people[0].family), \(people[0].given)"
            let rest = people.dropFirst().prefix(9).map { "\($0.given) \($0.family)" }
            return rest.isEmpty ? first : ([first] + rest.dropLast()).joined(separator: ", ") + ", and " + rest.last!
        case .harvard, .cardiffHarvard:
            let list = people.prefix(10).map { "\($0.family), \($0.initials)" }
            return list.count == 1 ? list[0] : list.dropLast().joined(separator: ", ") + " and " + list.last!
        }
    }
}

/// The checks that need nothing but this Mac.
public enum StandardChecks {
    public static func offline() -> [any Check] {
        [ReadabilityCheck(), CitationStyleCheck(), StyleGuideCheck(), EmailCheck(), WritingReportsCheck()]
    }

    /// The switches' defaults: what runs before the user changes anything. Editable word/phrase lists (inclusive
    /// language and plain-language wording) are Skills instead; this set covers the engines built into the app.
    public static let defaultEnabled: Set<CheckID> = [.readability, .citations, .styleGuide, .email,
                                                      .writingReports, .clarity, .academic, .translate]
}
