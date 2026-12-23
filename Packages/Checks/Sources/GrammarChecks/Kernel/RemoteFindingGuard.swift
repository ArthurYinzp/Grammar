import Foundation
import GrammarCore

/// The last check on what a remote model suggested for one text (`EditGuard.validateSuggestion`): protected code, names
/// and numbers stay as they are. Offline findings pass unchanged.
public struct RemoteFindingGuard {
    private let text: String
    private let options: CheckOptions
    private let protected: [NSRange]
    private let protectedWords: [String]
    private let numbers: [NSRange]
    private let alreadyValidated: Bool

    /// `alreadyValidated`: the findings passed `SuggestionValidator` when their reply was read.
    public init(text: String, options: CheckOptions, dictionary: PersonalDictionary, alreadyValidated: Bool) {
        self.text = text
        self.options = options
        self.alreadyValidated = alreadyValidated
        protected = options.protectTokens ? ProtectedTokens.ranges(in: text, extra: CodeDetector.blocks(in: text)) : []
        protectedWords = dictionary.words.sorted()
        numbers = EditFilter.numberRanges(in: text)
    }

    /// `finding` with the edit that may be shown; nil when it must not be.
    public func allowed(_ finding: Finding) -> Finding? {
        guard finding.isRemote else { return finding }
        guard let clean = EditGuard.validateSuggestion(
            finding.edit, category: finding.category, in: text, options: options, protected: protected,
            protectedWords: protectedWords, severity: finding.severity, confidence: finding.confidence,
            numberRanges: numbers, alreadyValidated: alreadyValidated) else { return nil }
        var out = finding
        out.edit = clean
        return out
    }
}
