import Foundation
import Testing
@testable import GrammarCore

@Suite struct SharedTextOffsetTests {
    /// Page 2 of the Word test document as Word 16 reported it (2026-11-30): shared range 1600+1513.
    static let page2 = "We packed the car on Friday night. There was so many bags that my brother had to sit with a backpack."
    static let documentStart = "Grammar big test document\n\nThis document is for probing long, multi-page fields."

    @Test func provesAWordPage() {
        let n = SharedTextOffset.sampleLength(of: Self.page2)
        let atShared = (Self.page2 as NSString).substring(to: n)
        let atZero = (Self.documentStart as NSString).substring(to: min(n, (Self.documentStart as NSString).length))
        #expect(SharedTextOffset.proves(value: Self.page2, atShared: atShared, atZero: atZero))
    }

    @Test func failsWhenTheFieldCountsInItsOwnValue() {
        // A field that counts in its value reads its own text at 0, and something else (or nothing) further on.
        let n = SharedTextOffset.sampleLength(of: Self.page2)
        let own = (Self.page2 as NSString).substring(to: n)
        #expect(!SharedTextOffset.proves(value: Self.page2, atShared: nil, atZero: own))
        #expect(!SharedTextOffset.proves(value: Self.page2, atShared: "", atZero: own))
        #expect(!SharedTextOffset.proves(value: Self.page2, atShared: own, atZero: own), "same text at both places")
    }

    @Test func failsOnMissingReadsAndBlankText() {
        #expect(!SharedTextOffset.proves(value: Self.page2, atShared: nil, atZero: nil))
        #expect(!SharedTextOffset.proves(value: "", atShared: "", atZero: "x"))
        #expect(!SharedTextOffset.proves(value: "\n\n  ", atShared: "\n\n  ", atZero: "Grammar"))
        // A page that starts with a break is still proven by its text.
        let page3 = "\nSection 5: Instructions for new employees"
        #expect(SharedTextOffset.proves(value: page3, atShared: page3, atZero: "Grammar big test document\n\nThis docum"))
    }

    @Test func sampleIsCappedAndNeverSplitsAnEmoji() {
        #expect(SharedTextOffset.sampleLength(of: "") == 0)
        #expect(SharedTextOffset.sampleLength(of: "short") == 5)
        #expect(SharedTextOffset.sampleLength(of: String(repeating: "a", count: 200)) == 64)
        let emoji = String(repeating: "a", count: 63) + "😀 tail"
        #expect(SharedTextOffset.sampleLength(of: emoji) == 65)
    }

    @Test func mapsRangesBothWays() {
        let s = SharedTextOffset(offset: 1600)
        let r = NSRange(location: 40, length: 4)
        #expect(s.shared(r) == NSRange(location: 1640, length: 4))
        #expect(s.field(s.shared(r)) == r)
        #expect(s.field(NSRange(location: 1600, length: 1513)) == NSRange(location: 0, length: 1513))
        #expect(s.field(NSRange(location: 17, length: 0)) == nil, "a caret on an earlier page")
        let none = NSRange(location: NSNotFound, length: 0)
        #expect(s.field(none) == none)
    }
}
