import AppKit
import ApplicationServices
import Carbon

/// The Accessibility API, one element at a time: attributes, focus and frames as the app reports them, with no app
/// quirk applied. The other `AX` files build on it, each on the ones before:
/// `AX+Geometry` (corrected frames and rects) ← `AX+Fields` (what kind of field an element is) ← `RichText` and
/// `AX+Text` (text, selection and bounds of any field) ← `AX+Write` (the verified replacement).
enum AX {
    // MARK: Attributes

    static func copy(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v
    }

    static func string(_ el: AXUIElement, _ attr: String) -> String? {
        copy(el, attr) as? String
    }

    static func param(_ el: AXUIElement, _ attr: String, _ p: CFTypeRef) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, attr as CFString, p, &v) == .success else { return nil }
        return v
    }

    static func setSelectedText(_ el: AXUIElement, _ text: String) -> Bool {
        AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    static func isValueSettable(_ el: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }

    /// The element's DOM classes (Chromium web content only; empty elsewhere).
    static func domClasses(_ el: AXUIElement) -> [String] {
        (copy(el, "AXDOMClassList") as? [String]) ?? []
    }

    // MARK: Elements and frames

    /// Element frame as AX reports it (top-left origin, y down), with no app quirk applied.
    static func axFrame(_ el: AXUIElement) -> CGRect? {
        guard let p = copy(el, kAXPositionAttribute), let s = copy(el, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    /// AX global coordinates (top-left origin of the primary screen, y down) → Cocoa (bottom-left, y up).
    static func cocoa(_ r: CGRect) -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: r.minX, y: primary.frame.maxY - r.minY - r.height, width: r.width, height: r.height)
    }

    static func element(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        guard let v = copy(el, attr), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// The window that holds `el`.
    static func window(of el: AXUIElement) -> AXUIElement? {
        element(el, kAXWindowAttribute)
    }

    /// The nearest scroll area around `el` (a few levels up), or nil.
    static func scrollArea(around el: AXUIElement) -> AXUIElement? {
        var cur = el
        for _ in 0..<8 {
            guard let parent = element(cur, kAXParentAttribute) else { return nil }
            if string(parent, kAXRoleAttribute) == (kAXScrollAreaRole as String) { return parent }
            cur = parent
        }
        return nil
    }

    // MARK: Focus and secure fields

    static func focusedElement(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        if let v = copy(app, kAXFocusedUIElementAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() {
            return (v as! AXUIElement)
        }
        let sys = AXUIElementCreateSystemWide()
        if let v = copy(sys, kAXFocusedUIElementAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() {
            return (v as! AXUIElement)
        }
        return nil
    }

    /// Some app has secure input on (a password field has the keyboard): nothing may be read or written.
    static var secureInputIsOn: Bool { IsSecureEventInputEnabled() }

    static func isFocused(_ el: AXUIElement, pid: pid_t) -> Bool {
        guard let f = focusedElement(pid: pid) else { return false }
        return CFEqual(f, el)
    }

    /// What the app reports as focused, for the log: role and owning pid, no text.
    static func focusDescription(pid: pid_t) -> String {
        guard let f = focusedElement(pid: pid) else { return "nothing focused" }
        var owner: pid_t = 0
        AXUIElementGetPid(f, &owner)
        return "\(string(f, kAXRoleAttribute) ?? "?") in pid \(owner)" + (owner == pid ? "" : " (not the target app)")
    }

    static func isSecureField(_ el: AXUIElement) -> Bool {
        let role = string(el, kAXRoleAttribute) ?? ""
        let subrole = string(el, kAXSubroleAttribute) ?? ""
        return subrole == (kAXSecureTextFieldSubrole as String) || role == "AXSecureTextField"
    }
}
