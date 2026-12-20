import AppKit
import SwiftUI

/// `NSVisualEffectView` fallback for macOS 14–25 and `.withinWindow` blending contexts.
struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.state = .active
        v.isEmphasized = false
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
        // Follow the SwiftUI color scheme, so a view forced to light or dark gets a matching material.
        v.appearance = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)
    }
}

/// Native macOS 26/27 Liquid Glass surface (`NSGlassEffectView`).
/// Enables `effectIsInteractive` on macOS 27+ when used as a backdrop for interactive controls or popups.
@available(macOS 26.0, *)
struct LiquidGlassView: NSViewRepresentable {
    var cornerRadius: CGFloat = 20
    var capsule = false
    var clear = false
    var interactive = false
    var tintColor: Color? = nil
    var tintScale: CGFloat = 0.45

    final class GlassHostView: NSGlassEffectView {
        var isCapsule = false
        var fixedRadius: CGFloat = 20

        override func layout() {
            super.layout()
            cornerRadius = isCapsule ? bounds.height / 2 : fixedRadius
        }
    }

    private func resolveTint(for appearance: NSAppearance) -> NSColor? {
        guard let tintColor else { return nil }
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            if let srgb = NSColor(tintColor).usingColorSpace(.sRGB) {
                resolved = srgb.withAlphaComponent(min(0.65, srgb.alphaComponent * tintScale))
            }
        }
        return resolved
    }

    private func applyInteractive(_ v: GlassHostView) {
        if #available(macOS 27.0, *), v.responds(to: Selector(("setEffectIsInteractive:"))) {
            v.setValue(interactive, forKey: "effectIsInteractive")
        }
    }

    func makeNSView(context: Context) -> GlassHostView {
        let v = GlassHostView()
        let appearance = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua) ?? NSApp.effectiveAppearance
        v.appearance = appearance
        v.style = clear ? .clear : .regular
        v.isCapsule = capsule
        v.fixedRadius = cornerRadius
        v.tintColor = resolveTint(for: appearance)
        applyInteractive(v)
        return v
    }

    func updateNSView(_ v: GlassHostView, context: Context) {
        let appearance = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua) ?? NSApp.effectiveAppearance
        v.appearance = appearance
        v.style = clear ? .clear : .regular
        v.isCapsule = capsule
        v.fixedRadius = cornerRadius
        v.cornerRadius = capsule ? v.bounds.height / 2 : cornerRadius
        v.tintColor = resolveTint(for: appearance)
        applyInteractive(v)
    }
}

extension EnvironmentValues {
    /// Blending mode for every `GlassBackground` below; the gallery sets `.withinWindow`.
    @Entry var dsGlassBlending: NSVisualEffectView.BlendingMode = .behindWindow
    /// False draws glass without the system blur (a translucent `window` fill under the tint): for popups drawn
    /// scaled inside a SwiftUI scene (`PopupPreview`), where a system backdrop view doesn't follow the scale.
    @Entry var dsGlassBlur = true
    /// Overrides `DS.popupOpacity` for the popups below (the Appearance preview follows the slider live).
    @Entry var dsPopupOpacity: Double? = nil
    /// Enables interactive Liquid Glass feedback on macOS 27+ surfaces.
    @Entry var dsGlassInteractive = false
}

/// Glass material (§2.2): native Liquid Glass (`NSGlassEffectView`) on macOS 26/27 (with interactive feedback on
/// macOS 27+), and `NSVisualEffectView` blur fallback on macOS 14–25. With Increase Contrast or Reduce Transparency
/// it becomes a solid opaque `window` fill with a crisp border (§11).
///
/// `popup` marks a correction popup (card, bubble, toast): it follows Settings › Appearance › Popup opacity
/// (`DS.popupOpacity`). The menu-bar popover and Settings keep the standard glass.
struct GlassBackground<S: Shape>: View {
    let shape: S
    var tint: Color = DS.glass
    var highlight = true
    var popup = false
    var cornerRadius: CGFloat? = nil
    var capsule = false
    var interactive: Bool? = nil
    @Environment(\.dsGlassBlending) private var blending
    @Environment(\.dsGlassBlur) private var blur
    @Environment(\.dsPopupOpacity) private var opacityOverride
    @Environment(\.dsGlassInteractive) private var envInteractive
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let o = opacityOverride ?? DS.popupOpacity
        let glass = popup ? DS.popupGlass(o) : 1
        let solid = popup ? DS.popupSolid(o) : 0
        let blurAlpha = glass < 1 ? DS.popupBlurAlpha(glass: glass, tintAlpha: DS.alpha(of: tint, colorScheme: colorScheme)) : 1
        let isInteractive = interactive ?? envInteractive
        if contrast.isIncreased {
            shape.fill(DS.window).overlay(shape.stroke(DS.separatorHigh, lineWidth: 1))
        } else if reduceTransparency {
            shape.fill(DS.window).overlay(shape.stroke(DS.edge, lineWidth: 1))
        } else if #available(macOS 26.0, *), blur, blending == .behindWindow {
            ZStack {
                LiquidGlassView(
                    cornerRadius: cornerRadius ?? DS.Radius.card,
                    capsule: capsule,
                    clear: false,
                    interactive: isInteractive,
                    tintColor: tint,
                    tintScale: CGFloat(0.45 * glass)
                )
                .clipShape(shape)
                .opacity(max(0.35, blurAlpha))
                if solid > 0 { shape.fill(DS.window.opacity(solid)) }
            }
            .overlay(shape.stroke(DS.glassBorder, lineWidth: 0.75))
        } else {
            ZStack {
                Group {
                    if blur {
                        VisualEffectBlur(material: .popover, blending: blending).clipShape(shape)
                    } else {
                        shape.fill(DS.window.opacity(0.9))
                    }
                }
                .opacity(blurAlpha)
                shape.fill(tint).opacity(glass)
                if solid > 0 { shape.fill(DS.window.opacity(solid)) }
                if highlight { InnerTopHighlight(shape: shape, color: DS.glassHighlight) }
            }
            // A centered 1 pt stroke puts 0.5 pt outside the shape, like CSS `0 0 0 .5px`.
            .overlay(shape.stroke(DS.edge, lineWidth: 1))
        }
    }
}

/// A hairline between sections: 0.5 pt `separator`, or 1 pt `separatorHigh` with Increase Contrast (§11).
/// `color` overrides the normal color (the island uses `hudControl`; with Increase Contrast, `hudRingHigh`).
struct DSSeparator: View {
    var color: Color = DS.separator
    var highColor: Color = DS.separatorHigh
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle().fill(contrast.isIncreased ? highColor : color).frame(height: contrast.isIncreased ? 1 : 0.5)
    }
}

/// CSS `inset 0 1px 0 color`: the shape minus itself shifted down 1 pt, which leaves a thin crescent at the top.
struct InnerTopHighlight<S: Shape>: View {
    let shape: S
    let color: Color
    var body: some View {
        GeometryReader { geo in
            let rect = CGRect(origin: .zero, size: geo.size)
            let outer = shape.path(in: rect)
            let inner = shape.path(in: rect.offsetBy(dx: 0, dy: 1))
            outer.subtracting(inner).fill(color)
        }
        .allowsHitTesting(false)
    }
}

/// Island background (§2.2 HUD) with native dark-tinted Liquid Glass on macOS 26/27 (solid opaque fallback for
/// Increase Contrast, Reduce Transparency, or macOS 14–25).
struct HUDBackground<S: Shape>: View {
    let shape: S
    @Environment(\.dsGlassBlending) private var blending
    @Environment(\.dsGlassBlur) private var blur
    @Environment(\.dsPopupOpacity) private var opacityOverride
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        let o = opacityOverride ?? DS.popupOpacity
        let fill = contrast.isIncreased || reduceTransparency ? 1 : DS.popupHUD(o)
        let ring = shape.stroke(contrast.isIncreased ? DS.hudRingHigh : DS.hudRing, lineWidth: contrast.isIncreased ? 1 : 0.75)
        if contrast.isIncreased || reduceTransparency {
            shape.fill(DS.hud).overlay(ring).dsShadow(DS.islandShadow)
        } else if #available(macOS 26.0, *), blur, blending == .behindWindow, fill < 1 {
            ZStack {
                LiquidGlassView(
                    cornerRadius: DS.Radius.island,
                    capsule: false,
                    clear: true,
                    interactive: true,
                    tintColor: Color.black,
                    tintScale: 0.72
                )
                .clipShape(shape)
                shape.fill(DS.hud.opacity(max(0.42, fill * 0.72))).overlay(ring)
            }
            .dsShadow(DS.islandShadow)
        } else if fill >= 1 {
            shape.fill(DS.hud).overlay(ring).dsShadow(DS.islandShadow)
        } else {
            ZStack {
                shape.fill(Color.black)
                    .dsShadow(DS.islandShadow)
                    .mask {
                        ZStack {
                            Rectangle().padding(-64)
                            shape.blendMode(.destinationOut)
                        }
                        .compositingGroup()
                    }
                shape.fill(DS.hud.opacity(fill)).overlay(ring)
            }
        }
    }
}
