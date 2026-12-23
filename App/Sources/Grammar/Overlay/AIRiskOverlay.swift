import AppKit
import GrammarChecks
import GrammarCore

/// Shared helper for computing screen-clipped AI-risk highlight marks across `ReviewController` and `InsightsController`.
@MainActor
enum AIHighlightLayout {
    struct Entry {
        let range: NSRange
        let level: AIStyleSignals.SentenceRiskLevel
    }

    static func marks(
        entries: [Entry],
        in text: String,
        offset: Int,
        surface: TextSurface,
        clip: CGRect?
    ) -> (marks: [AIRiskMark], clip: CGRect)? {
        guard !entries.isEmpty else { return nil }
        let visibleRange = surface.visibleCharacterRange()
        let nsLen = (text as NSString).length
        var marks: [AIRiskMark] = []
        var allRects: [CGRect] = []
        for item in entries {
            let shifted = NSRange(location: offset + item.range.location, length: item.range.length)
            guard shifted.length > 0, NSMaxRange(shifted) <= nsLen else { continue }
            if let visibleRange, NSIntersectionRange(shifted, visibleRange).length == 0 { continue }
            guard let rects = surface.lineRects(shifted, in: text), !rects.isEmpty else { continue }
            let kept = clip.map { c in rects.filter { c.contains(CGPoint(x: $0.midX, y: $0.midY)) } } ?? rects
            guard !kept.isEmpty else { continue }
            marks.append(AIRiskMark(rects: kept, level: item.level))
            allRects.append(contentsOf: kept)
        }
        guard !marks.isEmpty, let first = allRects.first else { return nil }
        let resolvedClip = clip ?? allRects.dropFirst().reduce(first) { $0.union($1) }
        return (marks, resolvedClip)
    }
}

/// A click-through window that marks a few rects in the field for two seconds.
@MainActor
final class HighlightPanel {
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    deinit {
        hideWork?.cancel()
    }

    func show(_ rects: [CGRect], risk: AIStyleSignals.SentenceRiskLevel? = nil) {
        let union = rects.dropFirst().reduce(rects[0]) { $0.union($1) }.insetBy(dx: -3, dy: -3)
        let p = panel ?? {
            let p = NSPanel(contentRect: union, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.level = .statusBar
            p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .transient]
            return p
        }()
        panel = p
        p.setFrame(union, display: false)
        let view = NSView(frame: NSRect(origin: .zero, size: union.size))
        view.wantsLayer = true
        let fill: NSColor
        let border: NSColor
        switch risk {
        case .high:
            let base = NSColor(DS.aiHigh)
            fill = base.withAlphaComponent(0.32)
            border = base.withAlphaComponent(0.88)
        case .medium:
            let base = NSColor(DS.aiMedium)
            fill = base.withAlphaComponent(0.28)
            border = base.withAlphaComponent(0.85)
        default:
            fill = NSColor.systemYellow.withAlphaComponent(0.35)
            border = NSColor.systemOrange.withAlphaComponent(0.8)
        }
        for r in rects {
            let l = CALayer()
            l.frame = r.offsetBy(dx: -union.minX, dy: -union.minY).insetBy(dx: -2, dy: -1)
            l.cornerRadius = 3
            l.backgroundColor = fill.cgColor
            l.borderColor = border.cgColor
            l.borderWidth = 1.2
            view.layer?.addSublayer(l)
        }
        p.contentView = view
        p.alphaValue = 1
        p.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        panel?.orderOut(nil)
    }
}

/// One AI-risk sentence's line rects on screen (Cocoa coordinates) and its risk level.
struct AIRiskMark: Equatable {
    var rects: [CGRect]
    var level: AIStyleSignals.SentenceRiskLevel
}

/// Persistent, click-through overlay highlighting High/Medium AI-risk sentences directly over the target field.
/// Non-activating and clipped to the field's visible frame; clears automatically when the panel closes or switches tabs.
@MainActor
final class AIRiskOverlay {
    private let panel: NSPanel
    private let view = AIRiskOverlayView()
    private static let margin: CGFloat = 6

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .grammarUnderlines
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = view
        view.wantsLayer = true
    }

    func show(_ marks: [AIRiskMark], clip: CGRect) {
        panel.level = .grammarUnderlines
        let frame = clip.insetBy(dx: -Self.margin, dy: -Self.margin).integral
        let moved = panel.frame != frame
        if moved { panel.setFrame(frame, display: false) }
        view.clip = clip.offsetBy(dx: -frame.minX, dy: -frame.minY)
        if view.marks != marks || moved {
            view.marks = marks
            view.needsDisplay = true
        }
        panel.alphaValue = 1
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func suspend() {
        panel.alphaValue = 0
    }

    func hide() {
        view.marks = []
        panel.orderOut(nil)
    }
}

private final class AIRiskOverlayView: NSView {
    var marks: [AIRiskMark] = []
    var clip: CGRect = .zero

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let window, !marks.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: clip.insetBy(dx: -3, dy: -3)).addClip()
        let increaseContrast = DS.A11y.increaseContrast
        for mark in marks {
            let isHigh = mark.level == .high
            let base = NSColor(isHigh ? DS.aiHigh : DS.aiMedium)
            let fillAlpha: CGFloat = increaseContrast ? (isHigh ? 0.30 : 0.24) : (isHigh ? 0.20 : 0.14)
            let strokeAlpha: CGFloat = increaseContrast ? 0.90 : (isHigh ? 0.68 : 0.55)
            for screenRect in mark.rects {
                let r = screenRect.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY).insetBy(dx: -1.5, dy: -0.5)
                let box = NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3)
                base.withAlphaComponent(fillAlpha).setFill()
                box.fill()

                let line = NSBezierPath()
                line.lineWidth = isHigh ? (increaseContrast ? 2.2 : 1.6) : (increaseContrast ? 1.8 : 1.2)
                line.lineCapStyle = .round
                if !isHigh {
                    let pattern: [CGFloat] = [4, 3]
                    line.setLineDash(pattern, count: 2, phase: 0)
                }
                line.move(to: CGPoint(x: r.minX + 1, y: r.minY))
                line.line(to: CGPoint(x: r.maxX - 1, y: r.minY))
                base.withAlphaComponent(strokeAlpha).setStroke()
                line.stroke()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
