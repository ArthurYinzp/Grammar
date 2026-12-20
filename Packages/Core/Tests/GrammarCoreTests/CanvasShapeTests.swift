import Testing
@testable import GrammarCore

@Suite struct CanvasShapeTests {
    struct N: CanvasShape.Node {
        var role: String
        var children: [N] = []
        init(_ role: String, _ children: [N] = []) { self.role = role; self.children = children }
    }

    private func word(_ layout: [N]) -> N {
        N("AXSplitGroup", [N("AXGroup", [N("AXScrollArea", [N("AXLayoutArea", layout), N("AXScrollBar"), N("AXScrollBar")])])])
    }

    @Test func pages() {
        #expect(CanvasShape.isDormant(N("AXScrollArea", [N("AXScrollBar"), N("AXScrollBar")])))
        #expect(!CanvasShape.isDormant(N("AXScrollArea", [N("AXLayoutArea"), N("AXScrollBar")])))
        #expect(!CanvasShape.isDormant(N("AXScrollArea")))
    }

    @Test func word() {
        #expect(CanvasShape.isDormant(word([])))
        #expect(!CanvasShape.isDormant(word([N("AXGroup", [N("AXTextArea")])])), "its pages are there")
    }

    @Test func otherSplitViews() {
        #expect(!CanvasShape.isDormant(N("AXSplitGroup", [N("AXScrollArea", [N("AXOutline"), N("AXScrollBar")]), N("AXTextArea")])))
        #expect(!CanvasShape.isDormant(N("AXGroup", [N("AXScrollArea", [N("AXLayoutArea")])])))
    }
}
