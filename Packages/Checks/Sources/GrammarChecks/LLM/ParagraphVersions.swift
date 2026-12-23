import Foundation
import GrammarCore

/// The versions of a paragraph that may be offered as its replacement.
public enum ParagraphVersions {
    /// One line each, different from the original and from each other, in English, of a sane length, and still holding
    /// every link, address, code span, mention, number, citation, proper name and personal-dictionary word of the
    /// original.
    public static func usable(_ versions: [String], for original: String,
                              context: AdvancedPromptContext = AdvancedPromptContext()) -> [String] {
        let ns = original as NSString
        let kept = ProtectedTokens.ranges(in: original).map { ns.substring(with: $0) }
        var out: [String] = []
        for v in versions {
            let line = v.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            guard !line.isEmpty, line != original, !out.contains(line), line.utf16.count <= ns.length * 3 + 200,
                  !AdvancedCheck.containsChinese(line) || AdvancedCheck.containsChinese(original),
                  kept.allSatisfy({ line.contains($0) }),
                  SuggestionValidator.preservesFacts(original: original, replacement: line,
                                                      protectedWords: context.personalDictionary) else { continue }
            out.append(line)
        }
        return out
    }
}

/// Why a rewrite has nothing to offer.
public enum RewriteError: Error, Equatable, LocalizedError {
    case unreadable, noVersion

    public var errorDescription: String? {
        switch self {
        case .unreadable: String(localized: "The answer couldn't be read")
        case .noVersion: String(localized: "No usable version came back")
        }
    }
}
