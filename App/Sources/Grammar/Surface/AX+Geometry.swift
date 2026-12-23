import AppKit
import ApplicationServices

/// Frames and rects in Cocoa coordinates, with the corrections some apps need (`VCLGeometry`, `SharedTextFields`).
extension AX {
    /// Element frame converted from AX (top-left origin of the primary screen) to Cocoa coordinates.
    static func frame(_ el: AXUIElement) -> CGRect? {
        guard var r = axFrame(el) else { return nil }
        if let shift = VCLGeometry.elementShift(el) { r.origin.y += shift }
        return cocoa(r)
    }

    /// The part of `el` the user can see: its frame clipped to its scroll area and window. Nil if unknown.
    static func visibleFrame(_ el: AXUIElement) -> CGRect? {
        var clip = frame(el)
        // A field frame that lies wholly outside its own window is wrong (an app that flips y with the wrong
        // screen height): clip to the window, which apps report correctly, so bounds can still be checked.
        if let own = clip, let w = window(of: el).flatMap(frame), !own.intersects(w) { clip = w }
        for other in [scrollArea(around: el), window(of: el)].compactMap({ $0 }) {
            guard let f = frame(other) else { continue }
            clip = clip.map { $0.intersection(f) } ?? f
        }
        guard let clip, !clip.isNull, clip.width > 1, clip.height > 1 else { return nil }
        return clip
    }

    /// `AXBoundsForRange` on `el` with `range` as given (moved into the shared text for a field that counts there,
    /// `SharedTextFields`).
    static func rawBounds(_ el: AXUIElement, _ range: NSRange) -> CGRect? {
        let range = SharedTextFields.offset(for: el)?.shared(range) ?? range
        var cf = CFRange(location: range.location, length: range.length)
        guard let p = AXValueCreate(.cfRange, &cf), let v = param(el, kAXBoundsForRangeParameterizedAttribute, p)
        else { return nil }
        return rect(v, shiftY: VCLGeometry.boundsShift(el) ?? 0)
    }

    /// An AX rect value converted to Cocoa coordinates (after moving it `shiftY` down in AX coordinates, for an
    /// app quirk); nil when empty or not finite.
    static func rect(_ v: CFTypeRef, shiftY: CGFloat = 0) -> CGRect? {
        guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        guard AXValueGetValue(v as! AXValue, .cgRect, &r), r.width > 0, r.height > 0,
              r.width.isFinite, r.height.isFinite else { return nil }
        r.origin.y += shiftY
        return cocoa(r)
    }
}
