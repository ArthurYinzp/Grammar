import Foundation
import Testing
@testable import GrammarCore

@Suite struct AnchoredEditTests {
    private func anchored(_ from: String, _ to: String) -> [Edit] {
        Diff.edits(from: from, to: to).map { $0.anchored(in: from) }
    }

    @Test func insertedWordTakesTheNextWholeWord() {
        let text = "Dessi said doesn’t matter."
        let e = anchored(text, "Dessi said it doesn’t matter.")
        #expect(e.count == 1)
        #expect(e[0].original == "doesn’t")
        #expect(e[0].replacement == "it doesn’t")
        #expect(Diff.apply(e, to: text) == "Dessi said it doesn’t matter.")
    }

    @Test func trailingSpaceOfAReplacementTakesTheNextWholeWord() {
        let text = "Second item is fine."
        let e = anchored(text, "The second item is fine.")
        #expect(e.allSatisfy { !($0.replacement.last?.isWhitespace ?? false) })
        #expect(Diff.apply(e, to: text) == "The second item is fine.")

        let merged = "I recieved email yesterday."
        let m = anchored(merged, "I received an email yesterday.")
        #expect(m.count == 1)
        #expect(m[0].original == "recieved email")
        #expect(m[0].replacement == "received an email")
        #expect(Diff.apply(m, to: merged) == "I received an email yesterday.")
    }

    @Test func leadingSpaceTakesThePreviousWholeWord() {
        let text = "I like it"
        let e = Edit(range: NSRange(location: 9, length: 0), original: "", replacement: " a lot").anchored(in: text)
        #expect(e.original == "it")
        #expect(e.replacement == "it a lot")
        #expect(e.range == NSRange(location: 7, length: 2))
    }

    @Test func spaceAfterPunctuationTakesFollowingWordWhole() {
        let text = "Hello,world!"
        let e = Edit(range: NSRange(location: 6, length: 0), original: "", replacement: " ").anchored(in: text)
        #expect(e.original == ",world")
        #expect(e.replacement == ", world")
        #expect(Diff.apply([e], to: text) == "Hello, world!")
    }

    @Test func midWordEditExpandsToWordBoundaries() {
        let text = "She walked home."
        let e = Edit(range: NSRange(location: 8, length: 2), original: "ed", replacement: "s").anchored(in: text)
        #expect(e.original == "walked")
        #expect(e.replacement == "walks")
        #expect(Diff.apply([e], to: text) == "She walks home.")

        let quoted = "Say 'hello' now."
        let q = Edit(range: NSRange(location: 5, length: 0), original: "", replacement: "the ").anchored(in: quoted)
        #expect(q.original == "hello")
        #expect(q.replacement == "the hello")
    }

    @Test func plainSwapIsUnchanged() {
        let text = "I has a car."
        let e = Diff.edits(from: text, to: "I have a car.")[0]
        #expect(e.anchored(in: text) == e)
    }

    @Test func neverTakesALineBreakObjectOrSpace() {
        let text = "Hi\n\u{FFFC}  x"
        // Leading space next to a line break, trailing space next to an object: unchanged.
        let a = Edit(range: NSRange(location: 3, length: 0), original: "", replacement: " a ")
        #expect(a.anchored(in: text) == a)
        let b = Edit(range: NSRange(location: 5, length: 0), original: "", replacement: " b ")
        #expect(b.anchored(in: text) == b)
    }

    @Test func emojiAndCJKNeighboursTakeOneComposedCharacter() {
        let text = "ok 👍"
        let e = Edit(range: NSRange(location: 3, length: 0), original: "", replacement: "so ").anchored(in: text)
        #expect(e.original == "👍")
        #expect(e.replacement == "so 👍")
        #expect(Diff.apply([e], to: text) == "ok so 👍")

        let cjk = "hello 世界你好"
        let c = Edit(range: NSRange(location: 6, length: 0), original: "", replacement: "my ").anchored(in: cjk)
        #expect(c.original == "世")
        #expect(c.replacement == "my 世")
        #expect(Diff.apply([c], to: cjk) == "hello my 世界你好")
    }

    @Test func endOfTextAndMismatchStayAsTheyAre() {
        let text = "Done"
        let end = Edit(range: NSRange(location: 4, length: 0), original: "", replacement: " now ")
        let anchoredEnd = end.anchored(in: text)
        #expect(anchoredEnd.original == "Done")
        #expect(anchoredEnd.replacement == "Done now ")
        let stale = Edit(range: NSRange(location: 0, length: 2), original: "XX", replacement: "a ")
        #expect(stale.anchored(in: text) == stale)
    }

    @Test func matchesAppliedWriteCatchesSmartPasteMidWordAndDoubleSpaces() {
        let before = "I bought apple."
        // Clean whole-word replacement succeeds (even with curly quotes or NBSP folded).
        #expect(Edit.matchesAppliedWrite(
            before: before,
            after: "I bought an apple.",
            range: NSRange(location: 9, length: 5),
            replacement: "an apple"
        ))
        // Smart Paste injecting a space after a sub-word write is rejected.
        #expect(!Edit.matchesAppliedWrite(
            before: before,
            after: "I bought an a pple.",
            range: NSRange(location: 9, length: 1),
            replacement: "an a"
        ))
        // Smart Paste doubling the space after a replaced word is rejected.
        #expect(!Edit.matchesAppliedWrite(
            before: "I has a car.",
            after: "I have  a car.",
            range: NSRange(location: 2, length: 3),
            replacement: "have"
        ))
        // Stray space injected before a paragraph break is rejected.
        #expect(!Edit.matchesAppliedWrite(
            before: "I went to store\nNext line",
            after: "I went to the store \nNext line",
            range: NSRange(location: 10, length: 5),
            replacement: "the store"
        ))
        // Valid write before a paragraph break succeeds.
        #expect(Edit.matchesAppliedWrite(
            before: "I went to store\nNext line",
            after: "I went to the store\nNext line",
            range: NSRange(location: 10, length: 5),
            replacement: "the store"
        ))
        // Curly quotes and NBSP at the boundary fold cleanly.
        #expect(Edit.matchesAppliedWrite(
            before: "I dont know 'it' well.",
            after: "I don’t\u{00A0}know ‘it’ well.",
            range: NSRange(location: 2, length: 4),
            replacement: "don't"
        ))
    }
}
