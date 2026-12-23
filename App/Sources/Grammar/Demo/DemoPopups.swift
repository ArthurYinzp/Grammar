#if DEBUG
import AppKit
import GrammarCore

/// DEBUG-only: shows the real card and toast panels with sample content (`--demo-popups`), so their window
/// sizing, glass and shadow can be checked with `screencapture -l` without running a check. `--all` adds the
/// bubble and the island (review); `--toast error|setup|none` shows that message. Never takes the keyboard.
@MainActor
enum DemoPopups {
    private static let card = CardPanel()
    private static let toast = ToastPanel()
    private static let bubble = BubblePanel()
    private static let island = IslandPanel()

    static func show() {
        let badge = UpdateController().popupBadge()
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let field = CGRect(x: screen.midX - 300, y: screen.midY + 40, width: 600, height: 160)
        card.show(CardState(category: .spelling, swap: FixSwap(old: "tomorow", new: "tomorrow"),
                            reason: "“tomorrow” is the correct spelling.",
                            dots: [.applied, .skipped, .current, .pending, .pending, .pending],
                            position: 1, pending: 4, applyAll: 4, footer: "On this Mac · Apple Intelligence",
                            update: badge),
                  field: field, makeKey: false)
        let toastField = CGRect(x: field.minX, y: screen.minY + 160, width: 600, height: 40)
        toast.show(ToastContent(kind: .success, title: "5 fixes applied · 1 kept", duration: 600), field: toastField)
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--toast"), i + 1 < args.count {
            let c = switch args[i + 1] {
            case "error": ToastContent(kind: .error, title: "Check failed: the request timed out", actionTitle: "Try again", action: {})
            case "setup": ToastContent(kind: .warning, title: "Accessibility access is off", actionTitle: "Open System Settings", action: {})
            default: ToastContent(kind: .success, title: CheckMessage.noMistakes)
            }
            toast.show(c, field: toastField)
        }
        // One window for `GRAMMAR_DEMO_SNAPSHOT`: the card, or the one `--snapshot` names.
        let shot = args.firstIndex(of: "--snapshot").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        defer {
            let n = ["toast": toast.windowNumber, "bubble": bubble.windowNumber, "island": island.windowNumber][shot ?? ""] ?? card.windowNumber
            DemoSnapshot.scheduleIfRequested(NSApp.window(withWindowNumber: n))
        }
        print("card window \(card.windowNumber) \(card.frame)")
        print("toast window \(toast.windowNumber) \(toast.frame)")
        if CommandLine.arguments.contains("--all") {
            let word = CGRect(x: field.maxX + 40, y: field.maxY - 20, width: 44, height: 18)
            bubble.show(CardState(category: .grammar, swap: FixSwap(old: "Their", new: "They're"),
                                  reason: "“Their” shows possession. Here you mean “they are”.",
                                  dots: [], position: 1, pending: 6, applyAll: 6, footer: "",
                                  update: badge),
                        word: word, makeKey: false)
            let next = [IslandFix(category: .clarity, swap: FixSwap(old: "the the", new: "the")),
                        IslandFix(category: .spelling, swap: FixSwap(old: "tomorow", new: "tomorrow"))]
            island.showReview(IslandReview(fix: IslandFix(category: .grammar, swap: FixSwap(old: "Their", new: "They're")),
                                           reason: "Grammar · “Their” shows possession. Here you mean “they are”.",
                                           upcoming: next, position: 1, pending: 6, applyAll: 6,
                                           update: badge),
                              field: field, makeKey: false)
            print("bubble window \(bubble.windowNumber) \(bubble.frame)")
            print("island window \(island.windowNumber) \(island.frame)")
        }
        fflush(stdout)
    }
}
#endif
