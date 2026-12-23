import SwiftUI

/// A hosting view that takes the first click, so buttons work in a panel of an app that isn't active.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
