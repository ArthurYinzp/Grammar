import AppKit

/// The paragraph an action works on, as it was when the list opened.
struct ParagraphTarget {
    let surface: TextSurface
    let pid: pid_t
    /// The whole text `range` refers to.
    let text: String
    let range: NSRange
    /// Where the paragraph is on screen (Cocoa), or the field when the app gives no text positions.
    let rect: CGRect?

    var paragraph: String { (text as NSString).substring(with: range) }
    /// The paragraph holds a mention or an attachment (an object replacement character), which a rewrite would delete.
    var holdsObject: Bool { paragraph.contains("\u{FFFC}") }
}
