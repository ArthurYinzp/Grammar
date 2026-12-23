import Foundation
import GrammarCore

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
