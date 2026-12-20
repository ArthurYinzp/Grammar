import XCTest
@testable import GrammarCore

final class PasteOnlyFieldsTests: XCTestCase {
    private let slack = PasteOnlyFields.Kind(pid: 42, role: "AXTextArea", classes: ["ql-editor", "c-texty_input"])

    func testIgnoredAccessibilityWriteThenPasteLearnsTheKind() {
        var f = PasteOnlyFields()
        XCTAssertFalse(f.contains(slack))
        XCTAssertTrue(f.record(slack, triedAccessibility: true, fieldUnchanged: true, pasted: true))
        XCTAssertTrue(f.contains(slack))
        // Learned once.
        XCTAssertFalse(f.record(slack, triedAccessibility: true, fieldUnchanged: true, pasted: true))
    }

    func testClassOrderDoesNotMatter() {
        var f = PasteOnlyFields()
        f.record(slack, triedAccessibility: true, fieldUnchanged: true, pasted: true)
        XCTAssertTrue(f.contains(PasteOnlyFields.Kind(pid: 42, role: "AXTextArea", classes: ["c-texty_input", "ql-editor"])))
    }

    func testOtherFieldsOfTheSameAppAreNotLearned() {
        var f = PasteOnlyFields()
        f.record(slack, triedAccessibility: true, fieldUnchanged: true, pasted: true)
        XCTAssertFalse(f.contains(PasteOnlyFields.Kind(pid: 42, role: "AXTextArea", classes: [])))
        XCTAssertFalse(f.contains(PasteOnlyFields.Kind(pid: 43, role: "AXTextArea", classes: ["ql-editor", "c-texty_input"])))
    }

    func testNothingIsLearnedWithoutAllThreeFacts() {
        var f = PasteOnlyFields()
        // The range couldn't be selected: the Accessibility write was never tried.
        XCTAssertFalse(f.record(slack, triedAccessibility: false, fieldUnchanged: true, pasted: true))
        // The field changed some other way: no paste happened.
        XCTAssertFalse(f.record(slack, triedAccessibility: true, fieldUnchanged: false, pasted: false))
        // The paste failed too: nothing says the paste is the way in.
        XCTAssertFalse(f.record(slack, triedAccessibility: true, fieldUnchanged: true, pasted: false))
        XCTAssertFalse(f.contains(slack))
    }

    func testForgetKindAndPid() {
        var f = PasteOnlyFields()
        let other = PasteOnlyFields.Kind(pid: 42, role: "AXTextField", classes: [])
        f.record(slack, triedAccessibility: true, fieldUnchanged: true, pasted: true)
        f.record(other, triedAccessibility: true, fieldUnchanged: true, pasted: true)
        f.forget(slack)
        XCTAssertFalse(f.contains(slack))
        XCTAssertTrue(f.contains(other))
        f.forget(pid: 42)
        XCTAssertFalse(f.contains(other))
    }

    func testOnlyTheLastKindsAreKept() {
        var f = PasteOnlyFields()
        for i in 0...PasteOnlyFields.capacity {
            f.record(PasteOnlyFields.Kind(pid: Int32(i), role: "AXTextArea", classes: []),
                     triedAccessibility: true, fieldUnchanged: true, pasted: true)
        }
        XCTAssertFalse(f.contains(PasteOnlyFields.Kind(pid: 0, role: "AXTextArea", classes: [])))
        XCTAssertTrue(f.contains(PasteOnlyFields.Kind(pid: Int32(PasteOnlyFields.capacity), role: "AXTextArea", classes: [])))
    }
}
