import GrammarCore

/// Everything the glass card shows for the current fix (design_code.md §5.4).
struct CardState: Equatable {
    var category: FixCategory
    var swap: FixSwap
    /// Nil hides the reason line (Settings › Writing › Explain each fix, from stage 5 on).
    var reason: String?
    /// One dot per fix in the session.
    var dots: [ProgressDots.Dot]
    /// "n of N": the current fix's position among the pending fixes, and the pending count.
    var position: Int
    var pending: Int
    /// How many fixes "Apply all" writes; nil when the main button applies the current one (`FixList.applyAllCount`).
    var applyAll: Int?
    /// "On this Mac · Apple Intelligence · 0.8 s", or "DeepSeek · DeepSeek Flash · 0.8 s" in cloud mode.
    var footer: String
    /// A cloud model checked the text: the footer shows a cloud instead of the lock.
    var cloud = false
    /// A newer Grammar waits (§8.10 "Popup badge"): the green pill, and from day 7 the banner.
    var update: UpdateNudge.Badge?
    /// True when the current fix carries a `ruleID` that can be muted globally.
    var canMuteRule = false
    /// Non-empty when the category can be muted for this specific app.
    var muteAppName: String?
    /// Single-word original eligible for "Add to dictionary".
    var dictionaryWord: String?
}

/// What the buttons of the card and the bubble do.
struct CardActions {
    var applyAll: () -> Void = {}
    var applyOne: () -> Void = {}
    var ignore: () -> Void = {}
    var muteRule: () -> Void = {}
    var muteCategory: () -> Void = {}
    var addToDictionary: () -> Void = {}
    /// The bubble's ‹ and ›.
    var previous: () -> Void = {}
    var next: () -> Void = {}
    var update: () -> Void = {}
    /// A click on one of the card's pending progress dots: make fix `index` (into the session's fixes) current.
    var select: (Int) -> Void = { _ in }
}
