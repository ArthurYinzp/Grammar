import Foundation
import GrammarCore
import Testing
@testable import GrammarChecks

@Suite struct EmailComposeCheckTests {
    @Test func splitsDraftAndQuotedReply() {
        let raw = """
        Hi Sam,
        Thanks for sending the proposal. I can review it by Friday.

        On Mon, Dec 14, 2026 at 10:00 AM Sam wrote:
        > Hi Alex,
        > Could you share feedback on the proposal this week?
        """
        let split = EmailContextSplitter.split(raw)
        #expect(split.draft.contains("Thanks for sending the proposal."))
        #expect(split.quotedContext.contains("Sam wrote:"))
        #expect(split.quotedContext.contains("Could you share feedback"))
    }

    @Test func parsesStructuredEmailSuggestionsAndTips() {
        let json = """
        {
          "tips": ["Lead with your confirmation.", "Mention the Friday deadline clearly."],
          "suggestions": [
            {"label": "Concise", "subject": "Re: Proposal review", "tone": "direct", "body": "Hi Sam,\\n\\nThanks for sending this over. I will review it and send feedback by Friday.\\n\\nBest,\\nAlex"},
            {"label": "Warm", "subject": "", "tone": "friendly", "body": "Hi Sam,\\n\\nThanks so much for sharing the proposal! I'll take a look and get back to you by Friday.\\n\\nBest,\\nAlex"}
          ]
        }
        """
        let parsed = EmailComposeCheck.parseStructured(json)
        #expect(parsed != nil)
        #expect(parsed?.tips.count == 2)
        #expect(parsed?.drafts.count == 2)
        #expect(parsed?.drafts[0].label == "Concise")
        #expect(parsed?.drafts[0].subject == "Re: Proposal review")
        #expect(parsed?.drafts[1].subject == nil)
    }
}
