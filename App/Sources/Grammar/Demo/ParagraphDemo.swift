#if DEBUG
import AppKit
import GrammarChecks

/// DEBUG `--paragraph-demo [menu|nokey|rewrite|academic|ai|running|failed] [--dark]`: the paragraph popup with sample content, without the
/// keyboard.
@MainActor
enum ParagraphDemo {
    private static let popup = ParagraphPopup()

    static func show(_ what: String, dark: Bool) {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let old = "We has discussed the plan on Monday and it is crucial that everyone delves into the details before the next meeting."
        let new = "We discussed the plan on Monday, and everyone should read the details before the next meeting."
        func card(_ title: String, _ symbol: String, _ r: ParagraphActionResult, note: String? = nil) -> ParagraphPopupContent {
            .result(ParagraphResultCard(title: title, symbol: symbol, original: old, face: .result(r, version: 0), note: note,
                                        model: "DeepSeek Flash"))
        }
        let content: ParagraphPopupContent
        switch what {
        case "rewrite":
            content = card("Improve", "sparkles", .init(versions: [new, old + " ", new + " "]),
                           note: "Replacing may remove bold, italics or links")
        case "academic":
            content = .result(ParagraphResultCard(
                title: "Academic", symbol: "graduationcap", original: old,
                face: .result(.init(versions: [new], level: .b2, aboveLevel: [["facilitate"]], newTerms: [["discussed", "facilitate"]]), version: 0),
                usage: ["facilitate": "26,424 works in Crossref (titles)"], model: "DeepSeek Flash"))
        case "running", "failed":
            content = .result(ParagraphResultCard(title: "Improve", symbol: "sparkles", working: "Rewriting…", original: old,
                                                  face: what == "running" ? .running : .failed("The answer couldn't be read"),
                                                  model: "DeepSeek Flash"))
        case "ai":
            let i = Insight(check: .aiRate, scores: [.init(id: "ai-rate", name: "AI rate", value: 64, detail: AIRateScale.detail(64, words: 200), about: AIRateScale.about)],
                            items: ["Stock words such as “crucial” and “delves”."])
            content = card("AI rate", "waveform.badge.magnifyingglass", .init(insight: i, versions: [new]))
        default:
            content = .menu(ParagraphActionMenu(registry: .standard, selected: 0, enabled: what != "nokey"))
        }
        let s = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        popup.show(content, near: CGRect(x: s.midX - 200, y: s.maxY - 160, width: 500, height: 60), makeKey: false)
        DemoSnapshot.scheduleIfRequested(popup.window)
    }
}
#endif
