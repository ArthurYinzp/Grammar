#if DEBUG
import AppKit
import GrammarChecks
import GrammarCore

/// DEBUG `--document-demo [tab] [--dark] [--nokey|--busy|--error|--empty]`: the document panel with invented text and
/// results. Its buttons do nothing.
@MainActor
enum DocumentDemo {
    private static var panel: DocumentPanel?

    static func show(tab: DocumentModel.Tab, dark: Bool, args: [String]) {
        let suite = "com.arthuryin.grammar.document-demo"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let first = "It is crucial that everyone delves into the details of the plan before the next meeting."
        let text = first + " " + Array(repeating: "The team met on Monday and talked about the new timetable for the garden project.", count: 5).joined(separator: " ")
        let model = DocumentModel()
        model.reset(text: args.contains("--empty") ? "A short note." : text, offset: 0, app: "Notes", isSelection: false)
        model.tab = tab
        model.hasDeepSeek = !args.contains("--nokey")
        model.llmName = "DeepSeek Flash"
        let all: [DocumentModel.Job] = [.correctness, .tone, .reader, .rubric, .paraphrase, .aiRate, .citationsFind, .emailCompose]
        if args.contains("--busy") {
            model.busy = Set(all)
        } else if args.contains("--error") {
            all.forEach { model.errors[$0] = "The request timed out" }
        } else if !args.contains("--empty") {
            fill(model, sentence: (text as NSString).range(of: first))
        }
        let p = DocumentPanel(model: model, settings: AppSettings(defaults: defaults))
        panel = p
        p.setContentSize(NSSize(width: 380, height: 700))
        p.place(near: nil)
        p.orderFrontRegardless()
        DemoSnapshot.scheduleIfRequested(p)
        print("document window \(p.windowNumber)")
        fflush(stdout)
    }

    private static func fill(_ model: DocumentModel, sentence: NSRange) {
        func add(_ i: Insight) { model.insights[i.check] = i }
        let mark = [Insight.Highlight(range: sentence, kind: "note", note: "Long sentence")]
        add(.init(check: .readability, scores: [.init(id: "r", name: "Readability", value: 72, detail: "Grade 8.1 · 87 words")], highlights: mark))
        add(.init(check: .writingReports, scores: [.init(id: "writing", name: "Writing report", value: 81),
                                                   .init(id: "c", name: "Conciseness", value: 74, detail: "Sticky sentences: 1")],
                  highlights: mark, items: ["Most sentences have a similar length."]))
        add(.init(check: .toneDetect, labels: [.init(name: "Formal", weight: 0.7), .init(name: "Friendly", weight: 0.3)], highlights: mark))
        add(.init(check: .aiRate, scores: [.init(id: "ai-rate", name: "AI rate", value: 64, detail: AIRateScale.detail(64, words: 87),
                                                 about: AIRateScale.about, lowerIsBetter: true)],
                  highlights: [.init(range: sentence, kind: "ai-high", note: "", score: 78)], items: ["Stock words such as “crucial” and “delves”."]))
        add(.init(check: .readerReactions, highlights: mark, items: ["Examiners may ask who is meant by “everyone”."]))
        add(.init(check: .rubric, scores: [.init(id: "g", name: "Structure", value: 65)], items: ["Add a clear conclusion."]))
        add(.init(check: .paraphrase, items: ["Everyone should read the plan before the next meeting."]))
        add(.init(check: .email, scores: [.init(id: "email", name: "Email", value: 77, about: "Structure and clarity")],
                  items: ["Add a subject line."]))
        model.emailTips = ["Say when you need an answer."]
        model.emailDrafts = [.init(label: "Short", subject: "Plan for Monday", body: "Hi Maya,\n\nCould you read the plan before Monday?\n\nBest,\nAlex", tone: "friendly")]
    }
}
#endif
