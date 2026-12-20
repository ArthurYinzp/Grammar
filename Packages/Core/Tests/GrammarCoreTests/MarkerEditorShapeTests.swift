import Testing
@testable import GrammarCore

/// Which element `MarkerEditorStrategy` takes as the editing root of a web editor with no text field (Proton Docs
/// on Safari 27.2), and which chains it leaves alone.
@Suite struct MarkerEditorShapeTests {
    typealias N = MarkerEditorShape.Node

    static let text = N(role: "AXStaticText", classes: [])
    static let web = N(role: "AXWebArea", classes: [])

    @Test func protonParagraphAsProbed() {
        // Probed 2026-12-04: static text → paragraph → editor root → group → web area → (outer page …).
        let chain = [Self.text, N(role: "AXGroup", classes: ["Lexical__paragraph", "Lexical__ltr"]),
                     N(role: "AXGroup", classes: ["docs-editor-root", "contents"]), N(role: "AXGroup", classes: []),
                     Self.web, N(role: "AXScrollArea", classes: []), N(role: "AXWebArea", classes: [])]
        #expect(MarkerEditorShape.rootIndex(in: chain) == 2)
    }

    @Test func listItemTakesTheListAsTheBlock() {
        // static text → span → list item → list → root → web area: the outermost Lexical element is the list.
        let chain = [Self.text, N(role: "AXGroup", classes: ["Lexical__textBold"]),
                     N(role: "AXGroup", classes: ["Lexical__listItem"]), N(role: "AXList", classes: ["Lexical__ul"]),
                     N(role: "AXGroup", classes: ["editor-root"]), Self.web]
        #expect(MarkerEditorShape.rootIndex(in: chain) == 4)
    }

    @Test func ordinaryPageIsLeftAlone() {
        let chain = [Self.text, N(role: "AXGroup", classes: ["article-body"]), N(role: "AXGroup", classes: []), Self.web]
        #expect(MarkerEditorShape.rootIndex(in: chain) == nil)
    }

    @Test func blockRightUnderTheWebAreaIsLeftAlone() {
        let chain = [Self.text, N(role: "AXGroup", classes: ["Lexical__paragraph"]), Self.web]
        #expect(MarkerEditorShape.rootIndex(in: chain) == nil)
    }

    @Test func rootMustBeAGroup() {
        let chain = [Self.text, N(role: "AXGroup", classes: ["Lexical__paragraph"]), N(role: "AXTextArea", classes: []), Self.web]
        #expect(MarkerEditorShape.rootIndex(in: chain) == nil)
    }

    @Test func noWebAreaNoEditor() {
        let chain = [Self.text, N(role: "AXGroup", classes: ["Lexical__paragraph"]), N(role: "AXGroup", classes: [])]
        #expect(MarkerEditorShape.rootIndex(in: chain) == nil)
    }

    @Test func lexicalClassesAboveTheNearestWebAreaDontCount() {
        // The block must sit inside the nearest web area (the editor's frame), not in the page around it.
        let chain = [Self.text, N(role: "AXGroup", classes: []), Self.web, N(role: "AXGroup", classes: ["Lexical__paragraph"]),
                     N(role: "AXGroup", classes: []), N(role: "AXWebArea", classes: [])]
        #expect(MarkerEditorShape.rootIndex(in: chain) == nil)
    }
}
