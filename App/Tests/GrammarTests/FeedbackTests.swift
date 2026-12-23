import Foundation
import GrammarChecks
@testable import Grammar
@testable import GrammarCore
import Testing

/// What the interface says about a check and about where the text goes (CLAUDE.md, "Interface rules").
@MainActor
struct FeedbackTests {

    private func result(total: Int, rejected: Int = 0, skipped: Int = 0, foreign: Int = 0, protected: Int = 0) -> CheckPipeline.Result {
        CheckResult(edits: [], rejectedChunks: rejected, skippedChunks: skipped, foreignChunks: foreign, protectedChunks: protected,
                    deferredChunks: 0, requests: 0, complete: true, covered: [], totalChunks: total)
    }

    @Test func noMistakesOnlyForTextThatWasChecked() {
        #expect(CheckMessage.withoutFixes(result(total: 2)) == CheckMessage(kind: .success, title: "No mistakes"))
        #expect(CheckMessage.withoutFixes(result(total: 3, foreign: 1)).title == "No mistakes")
        #expect(CheckMessage.withoutFixes(result(total: 2, foreign: 2)).title == "Only English is checked")
        #expect(CheckMessage.withoutFixes(result(total: 1, protected: 1)).title == "Nothing to check")
        #expect(CheckMessage.withoutFixes(result(total: 2, rejected: 1)).kind == .warning)
        #expect(CheckMessage.withoutFixes(result(total: 2, skipped: 1)).kind == .warning)
    }

    @Test func thePanelSaysWhereTheTextGoes() {
        let model = DocumentModel()
        let long = Array(repeating: "The team met on Monday to talk about the garden.", count: 10).joined(separator: " ")
        model.reset(text: long, offset: 0, app: "Notes", isSelection: false)
        model.tab = .tone
        #expect(model.destination == .needsKey)
        model.tab = .reports
        #expect(model.destination == .thisMac)
        model.hasDeepSeek = true
        #expect(model.destination == .thisMac)
        for tab in DocumentModel.Tab.allCases where tab != .reports {
            model.tab = tab
            guard case .sends(let line) = model.destination else { Issue.record("\(tab) hides that it sends text"); continue }
            #expect(line.contains("DeepSeek"))
        }
        // Nothing is sent before a button is pressed, whatever the length of the text.
        model.tab = .originality
        #expect(model.destination == .sends("Sends text to DeepSeek when run · similarity also uses Crossref and OpenAlex"))
        model.reset(text: "A short note.", offset: 0, app: "Notes", isSelection: false)
        #expect(model.destination == .sends("Sends text to DeepSeek when run · similarity also uses Crossref and OpenAlex"))
    }

    @Test func everyFunctionHasItsOwnNameAndSymbol() {
        #expect(Set(Feature.allCases.map(\.title)).count == Feature.allCases.count)
        #expect(Set(Feature.allCases.map(\.symbol)).count == Feature.allCases.count)
        let rate = ParagraphActionRegistry.standard.actions.first { $0.id == AIRateAction().id }
        #expect(rate?.title == Feature.aiRate.title && rate?.symbol == Feature.aiRate.symbol)
        #expect(SettingsPane.skills.title == Feature.skills.title && SettingsPane.skills.symbol == Feature.skills.symbol)
    }
}
