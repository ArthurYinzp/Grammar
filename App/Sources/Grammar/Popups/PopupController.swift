import AppKit

/// The correction popup of a review session: the glass card or the anchored bubble, picked from
/// `AppSettings.popupStyle` each time it opens (design_code.md §5.4, §5.5). Both have the same keys and
/// actions. The bubble needs a word to point at, so without one (the no-bounds fallback) the card is shown,
/// below the field, whatever the style.
@MainActor
final class PopupController {
    var onApplyAll: (() -> Void)? { didSet { forEachKeys { $0.onApplyAll = onApplyAll } } }
    var onApplyOne: (() -> Void)? { didSet { forEachKeys { $0.onApplyOne = onApplyOne } } }
    var onIgnore: (() -> Void)? { didSet { forEachKeys { $0.onIgnore = onIgnore } } }
    var onMuteRule: (() -> Void)? { didSet { forEachKeys { $0.onMuteRule = onMuteRule } } }
    var onMuteCategory: (() -> Void)? { didSet { forEachKeys { $0.onMuteCategory = onMuteCategory } } }
    var onAddToDictionary: (() -> Void)? { didSet { forEachKeys { $0.onAddToDictionary = onAddToDictionary } } }
    var onPrevious: (() -> Void)? { didSet { forEachKeys { $0.onPrevious = onPrevious } } }
    var onNext: (() -> Void)? { didSet { forEachKeys { $0.onNext = onNext } } }
    /// Esc.
    var onClose: (() -> Void)? { didSet { forEachKeys { $0.onClose = onClose } } }
    /// A click on the update badge.
    var onUpdate: (() -> Void)? { didSet { forEachKeys { $0.onUpdate = onUpdate } } }
    /// A click on a pending progress dot (card only; the bubble has no dots).
    var onSelect: ((Int) -> Void)? { didSet { forEachKeys { $0.onSelect = onSelect } } }
    /// A key the popup doesn't use (typing, Backspace, ⌘Z), key-down or key-up: the receiver closes the popup
    /// and passes the key on to the user's app.
    var onTyped: ((NSEvent) -> Void)? { didSet { forEachKeys { $0.forward = onTyped } } }

    private let settings: AppSettings
    private let card = CardPanel()
    private let bubble = BubblePanel()

    init(settings: AppSettings) {
        self.settings = settings
    }

    private func forEachKeys(_ body: (PopupKeys) -> Void) {
        body(card.keys)
        body(bubble.keys)
    }

    var isVisible: Bool { card.isVisible || bubble.isVisible }
    /// The card or bubble holds the keyboard (⏎ goes to it, not to the app).
    var isKey: Bool { card.isKey || bubble.isKey }

    /// Shows `state` under `word`, or below `field` without one. Switching between card and bubble (the style
    /// changed, or the fallback) hides the other first, so it pops in fresh.
    /// `makeKey: false` leaves the keyboard in the user's app until a click in the popup.
    func show(_ state: CardState, field: CGRect?, word: CGRect?, makeKey: Bool = true) {
        var state = state
        if !settings.explainFixes { state.reason = nil }
        if settings.popupStyle == .bubble, let word {
            if card.isVisible { card.hide() }
            bubble.show(state, word: word, makeKey: makeKey)
        } else {
            if bubble.isVisible { bubble.hide() }
            card.show(state, field: field, word: word, makeKey: makeKey)
        }
    }

    func hide() {
        card.hide()
        bubble.hide()
    }
}
