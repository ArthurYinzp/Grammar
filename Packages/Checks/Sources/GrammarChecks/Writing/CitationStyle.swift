import Foundation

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
