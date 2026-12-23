/// The actions Grammar offers, in the order they are listed.
public struct ParagraphActionRegistry: Sendable {
    public let actions: [any ParagraphAction]

    public init(_ actions: [any ParagraphAction]) { self.actions = actions }

    /// Streamlined quick-action menu: 2 distinct checks + 5 non-overlapping rewrites (no redundant Tone, Fluent,
    /// Simpler, Longer or Confident entries).
    public static let standard = make()

    public static func make(levels: WordLevels? = nil, isWord: (@Sendable (String) async -> Bool)? = nil) -> ParagraphActionRegistry {
        ParagraphActionRegistry(
            [AIRateAction(), ReaderReactionsAction()]
                + [RewriteAction.Style.improve, .shorter, .formal, .casual, .academic]
                .map { RewriteAction($0, levels: levels, isWord: isWord) })
    }

    public func actions(in group: ParagraphActionGroup) -> [any ParagraphAction] { actions.filter { $0.group == group } }
}
