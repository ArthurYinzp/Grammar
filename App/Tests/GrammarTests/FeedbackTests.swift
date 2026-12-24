import Foundation
import GrammarChecks
@testable import Grammar
@testable import GrammarCore
import Testing

/// What the interface says about a check (CLAUDE.md, "Interface rules").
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

    @Test func thePanelAsksForAKeyOnlyWhereItNeedsOne() {
        let model = DocumentModel()
        for tab in DocumentModel.Tab.allCases {
            model.tab = tab
            #expect(model.showsNeedsKey == (tab != .reports))
        }
        model.hasDeepSeek = true
        for tab in DocumentModel.Tab.allCases {
            model.tab = tab
            #expect(!model.showsNeedsKey)
        }
    }

    /// The Privacy pane is gone: a Mac that had it open last starts on General.
    @Test func aRemovedPaneFallsBackToGeneral() {
        #expect(SettingsPane(rawValue: "privacy") == nil)
        #expect(SettingsPane.general.matches("Logs"))
    }

    @Test func everyFunctionHasItsOwnNameAndSymbol() {
        #expect(Set(Feature.allCases.map(\.title)).count == Feature.allCases.count)
        #expect(Set(Feature.allCases.map(\.symbol)).count == Feature.allCases.count)
        let rate = ParagraphActionRegistry.standard.actions.first { $0.id == AIRateAction().id }
        #expect(rate?.title == Feature.aiRate.title && rate?.symbol == Feature.aiRate.symbol)
        #expect(SettingsPane.skills.title == Feature.skills.title && SettingsPane.skills.symbol == Feature.skills.symbol)
    }
}
