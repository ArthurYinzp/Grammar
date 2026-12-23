import Foundation

/// What an in-text citation looks like, for spotting academic prose. (`CitationStyleCheck` reads citations properly.)
public enum CitationPattern {
    /// "(Smith and Jones, 2020, p. 5)", "(Smith et al., 2020)".
    public static let authorYear =
        #"\([A-Z][A-Za-z\-]+(?:\s+(?:and|&)\s+[A-Z][A-Za-z\-]+|\s+et\s+al\.?)?,?\s+(?:19|20)\d{2}[a-z]?(?:,\s*pp?\.\s*\d+(?:-\d+)?)?\)"#
    /// "[3]", "[1, 4-6]".
    public static let numeric = #"\[\d+(?:\s*[-,;]\s*\d+)*\]"#
}
