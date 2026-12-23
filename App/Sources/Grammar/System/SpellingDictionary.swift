import AppKit

/// The system's spelling checker as a yes/no question, for words a rewrite adds. Local; nothing is learned.
enum SpellingDictionary {
    /// In the British or the American dictionary: a rewrite may use either.
    @MainActor
    static func knows(_ word: String) -> Bool {
        let checker = NSSpellChecker.shared
        return ["en_GB", "en_US"].contains { language in
            checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0,
                                  wordCount: nil).location == NSNotFound
        }
    }
}
