import AppKit
import SwiftUI

enum ParagraphPopupContent {
    case menu(ParagraphActionMenu)
    case result(ParagraphResultCard)
}

struct ParagraphPopupRoot: View {
    let content: ParagraphPopupContent?
    @ObservedObject var appear: AppearModel

    var body: some View {
        Group {
            switch content {
            case .menu(let m): m
            case .result(let r): r
            case nil: EmptyView()
            }
        }
        .focusEffectDisabled()  // the popup has its own keys; no ring on its first button
        .background(GlassBackground(shape: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous),
                                    popup: true, cornerRadius: DS.Radius.card, interactive: true))
        .dsShadow(DS.windowShadow)
        .modifier(PopInModifier(active: !appear.shown))
    }
}

/// The window of the paragraph's list and result: like the fix card it takes the keyboard without activating Grammar, so
/// the app being typed in stays in front.
@MainActor
final class ParagraphPopup {
    /// A key press (key code, no ⌘ ⌃ ⌥); false when it isn't used.
    var onKey: ((Int) -> Bool)?
    /// A key the popup doesn't use.
    var onTyped: ((NSEvent) -> Void)?
    /// A click in another app.
    var onClickOutside: (() -> Void)?

    private let appear = AppearModel()
    private let hosted: HostedPanel<ParagraphPopupRoot>
    private var panel: NSPanel { hosted.panel }
    private var monitors: [Any] = []
    private var generation = 0

    init() {
        hosted = HostedPanel(ParagraphPopupRoot(content: nil, appear: appear), canBecomeKey: true)
        hosted.panel.setAccessibilityLabel(String(localized: "Grammar paragraph actions"))
    }

    deinit {
        monitors.forEach { NSEvent.removeMonitor($0) }
    }

    var windowNumber: Int { panel.windowNumber }
    var window: NSWindow { panel }

    /// Below the paragraph, or above it when there is no room. `makeKey: false` only for the DEBUG demo.
    func show(_ content: ParagraphPopupContent, near rect: CGRect?, makeKey: Bool = true) {
        generation += 1
        let gen = generation
        let wasVisible = panel.isVisible
        if !wasVisible { appear.shown = false }
        let size = hosted.setRoot(ParagraphPopupRoot(content: content, appear: appear))
        hosted.place(shapeOrigin: PanelGeometry.origin(for: size, field: rect, gap: 8))
        hosted.raiseAboveTarget()
        if !wasVisible {
            panel.orderFrontRegardless()
            if makeKey { install() }
        }
        if !wasVisible || !appear.shown {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == gen, self.panel.isVisible else { return }
                withAnimation(DS.Motion.popIn) { self.appear.shown = true }
            }
        }
        if makeKey { panel.makeKey() }
    }

    func hide() {
        generation += 1
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        panel.orderOut(nil)
        appear.shown = false
    }

    private func install() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let used = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.windowNumber == self.panel.windowNumber else { return false }
                let plain = event.modifierFlags.isDisjoint(with: [.command, .control, .option])
                if !(plain && self.onKey?(Int(event.keyCode)) == true) { self.onTyped?(event) }
                return true
            }
            return used ? nil : event
        }
        let clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.onClickOutside?() }
        }
        monitors = [keys, clicks].compactMap { $0 }
    }
}
