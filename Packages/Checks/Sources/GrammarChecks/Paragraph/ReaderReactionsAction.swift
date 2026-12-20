import GrammarCore

/// What a reader takes away, asks, and stumbles over (`ReaderReactionsCheck`).
public struct ReaderReactionsAction: ParagraphAction {
    public init() {}
    public var id: String { "reader-reactions" }
    public var title: String { String(localized: "Reader reactions") }
    public var symbol: String { "person.2" }
    public var group: ParagraphActionGroup { .check }

    public func run(_ paragraph: String, context: CheckContext, client: any JSONCompleting) async throws -> ParagraphActionResult {
        try await insight(of: ReaderReactionsCheck(client: client), on: paragraph, context: context)
    }
}
