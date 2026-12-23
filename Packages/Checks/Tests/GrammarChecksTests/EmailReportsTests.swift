import Foundation
import GrammarCore
import Testing
@testable import GrammarChecks

@Suite struct EmailReportsTests {
    @Test func emailReportRecognisesStructureAndPossibleProblems() {
        let text = """
        Subject: A very long subject line about the quarterly project status, owners, deadlines, and final delivery plan

        Dear Alex,

        This is urgent. Please send the final report before Friday so the team can review it.

        Best regards,
        Sam
        """
        let report = EmailCheck.analyse(text)
        #expect(report.isEmail)
        #expect(report.hasSubject)
        #expect(report.hasGreeting)
        #expect(report.hasClosing)
        #expect(report.hasRequest)
        #expect(report.hasDeadline)
        #expect(report.structure < 100)
        #expect(report.tone < 100)
        #expect(report.overall < 100)
        #expect(!report.items.isEmpty)
    }

    @Test func emailReportIgnoresOrdinaryProse() {
        let text = "This is an ordinary paragraph about a project. It has no greeting or sign-off."
        #expect(!EmailCheck.analyse(text).isEmail)
    }

    @Test func writingReportsFindRepetitionClichéAndStickySentences() {
        let text = """
        The research team will review the research plan in order to prepare the study.
        At the end of the day, the research team will share the research findings with the research team.
        The results will help the research team improve the research process.
        The research team will publish the research summary tomorrow.
        """
        let report = WritingReportsCheck.analyse(text)
        #expect(report.words > 40)
        #expect(report.overused.contains { $0.word == "research" && $0.count >= 4 })
        #expect(!report.cliches.isEmpty)
        #expect(!report.echoes.isEmpty)
        #expect(!report.sticky.isEmpty)
        #expect(report.overall < 100)
        #expect(report.highlights.contains { $0.kind == "overused" })
        #expect(report.highlights.contains { $0.kind == "cliche" })
    }

    @Test func offlineChecksAreRegisteredAndDefaultOn() {
        let ids = Set(StandardChecks.offline().map(\.descriptor.id))
        #expect(ids.contains(.email))
        #expect(ids.contains(.writingReports))
        #expect(StandardChecks.defaultEnabled.contains(.email))
        #expect(StandardChecks.defaultEnabled.contains(.writingReports))
    }

    @Test func reportsAreInsightsOnlyAndNeedEnoughText() async throws {
        #expect(WritingReportsCheck.significantWithoutStatistics("There was a significant change in policy.").count == 1)
        #expect(WritingReportsCheck.significantWithoutStatistics("Scores rose significantly (p < 0.05). This is a significant gain.").isEmpty)
        let report = try await WritingReportsCheck().run(CheckInput(text: "Short text.", insights: true))
        #expect(report.findings.isEmpty)
        #expect(report.insights.isEmpty)
        let disabled = try await EmailCheck().run(CheckInput(text: """
        Subject: Hello

        Dear Alex,
        Please review this today.
        Best,
        Sam
        """, insights: false))
        #expect(disabled.insights.isEmpty)
    }
}
