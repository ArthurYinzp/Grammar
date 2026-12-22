import AppKit
import SwiftUI

/// Design tokens from design_code.md §2. The HTML reference (docs/design/grammar-design.html) is the source
/// of truth for every value; 1 CSS px = 1 pt. Views outside `Design/` use these and never a literal color.
enum DS {}

// MARK: - Colors (§2.1)

extension DS {
    /// A color with a light and a dark value, resolved against the view's effective appearance.
    static func dynamic(_ name: String, light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: NSColor.Name("DS." + name)) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    /// Brand and category colors follow the color tone (Settings › Appearance, `ColorTone`).
    static var brand: Color { palette.brand }
    static var brand2: Color { palette.brand2 }
    static var brandSoft: Color { palette.brandSoft }

    static let text = dynamic("text", light: .hex(0x1D1D1F), dark: .hex(0xF5F5F7))
    /// Raised from the HTML's .64 / .62 in stage 10 so secondary text is ≥ 4.5:1 on every surface (§11), including
    /// glass over black or white wallpapers and the popover's `control` tiles (measured with `--contrast-probe`).
    static let textSecondary = dynamic("textSecondary", light: .rgba(60, 60, 67, 0.82), dark: .rgba(235, 235, 245, 0.72))
    static let textTertiary = dynamic("textTertiary", light: .rgba(60, 60, 67, 0.48), dark: .rgba(235, 235, 245, 0.42))
    static let separator = dynamic("separator", light: .rgba(60, 60, 67, 0.13), dark: .rgba(255, 255, 255, 0.10))
    /// Separator lines and outlines with Increase Contrast on (§11): 1 pt, about 3:1 on `window`.
    static let separatorHigh = dynamic("separatorHigh", light: .rgba(60, 60, 67, 0.55), dark: .rgba(255, 255, 255, 0.42))

    static let window = dynamic("window", light: .hex(0xFCFCFD), dark: .hex(0x1E1D21))
    static let sidebar = dynamic("sidebar", light: .rgba(240, 238, 244, 0.78), dark: .rgba(40, 38, 46, 0.72))
    /// Tint raised from the HTML's .62 in stage 10 (§11): over a white wallpaper the dark glass was too light for
    /// secondary text, over a black one the light glass too dark.
    static let glass = dynamic("glass", light: .rgba(255, 255, 255, 0.70), dark: .rgba(36, 34, 40, 0.74))
    static let glassStrong = dynamic("glassStrong", light: .rgba(255, 255, 255, 0.86), dark: .rgba(34, 32, 38, 0.88))
    static let glassHighlight = dynamic("glassHighlight", light: .rgba(255, 255, 255, 0.9), dark: .rgba(255, 255, 255, 0.14))
    static let glassBorder = dynamic("glassBorder", light: .rgba(255, 255, 255, 0.55), dark: .rgba(255, 255, 255, 0.16))
    static let edge = dynamic("edge", light: .rgba(0, 0, 0, 0.10), dark: .rgba(0, 0, 0, 0.5))

    static let control = dynamic("control", light: .rgba(118, 118, 128, 0.12), dark: .rgba(118, 118, 128, 0.24))
    static let control2 = dynamic("control2", light: .rgba(120, 120, 128, 0.26), dark: .rgba(120, 120, 128, 0.38))
    static let controlOn = dynamic("controlOn", light: .hex(0xFFFFFF), dark: .hex(0x5A5A60))
    static let field = dynamic("field", light: .hex(0xFFFFFF), dark: .hex(0x2A2930))
    static let hover = dynamic("hover", light: .rgba(0, 0, 0, 0.05), dark: .rgba(255, 255, 255, 0.06))
    static let group = dynamic("group", light: .rgba(0, 0, 0, 0.035), dark: .rgba(255, 255, 255, 0.05))

    /// The Grammar mark's punctuation dot, fixed across color tones.
    static let iconAccent = Color(nsColor: .hex(0xB8F36B))
    /// An ink button: charcoal in light mode, near-white in dark mode, with the opposite label.
    static let ink = dynamic("ink", light: .hex(0x1E1D21), dark: .hex(0xF2F2F4))
    static let onInk = dynamic("onInk", light: .hex(0xFFFFFF), dark: .hex(0x1E1D21))

    static var catSpelling: Color { palette.catSpelling }
    static var catGrammar: Color { palette.catGrammar }
    static var catClarity: Color { palette.catClarity }
    static var catPunctuation: Color { palette.catPunctuation }
    static var catRewrite: Color { palette.catRewrite }
    static let ok = dynamic("ok", light: .hex(0x22B14C), dark: .hex(0x30D158))

    /// AI sentence risk highlight colors (high = coral/spelling, medium = amber/punctuation).
    static var aiHigh: Color { catSpelling }
    static var aiMedium: Color { catPunctuation }
    static var aiHighFill: Color { catSpelling.opacity(0.20) }
    static var aiMediumFill: Color { catPunctuation.opacity(0.16) }
    static var aiHighBorder: Color { catSpelling.opacity(0.55) }
    static var aiMediumBorder: Color { catPunctuation.opacity(0.48) }

    /// Island colors: dark in both themes.
    static let hud = dynamic("hud", light: .hex(0x0D0C10), dark: .hex(0x000000))
    static let hudText = Color(nsColor: .hex(0xF5F5F7))
    static let hudSecondary = Color(nsColor: .rgba(235, 235, 245, 0.6))
    /// Island secondary-button fill and divider (`rgba(255,255,255,.12)` in the HTML).
    static let hudControl = Color(nsColor: .rgba(255, 255, 255, 0.12))
    /// Keycap fill on the island's dark buttons (`.island kbd`, `rgba(255,255,255,.14)`).
    static let hudKbd = Color(nsColor: .rgba(255, 255, 255, 0.14))
    /// The island's 0.5 pt ring (`rgba(255,255,255,.08)`).
    static let hudRing = Color(nsColor: .rgba(255, 255, 255, 0.08))
    /// The island's ring and divider with Increase Contrast on.
    static let hudRingHigh = Color(nsColor: .rgba(255, 255, 255, 0.42))
    /// Gray status circle for info messages on the island (`--m-sec` in the dark theme).
    static let hudInfo = Color(nsColor: .rgba(235, 235, 245, 0.62))

    /// Constant white for text and glyphs on the brand gradient or a category fill.
    static let onAccent = Color.white
    /// Keycap fill on a gradient or colored button.
    static let kbdOnAccent = Color.white.opacity(0.24)
    /// 1 pt inner top highlight on primary buttons.
    static let primaryHighlight = Color.white.opacity(0.35)
    /// Small drop shadows inside controls (segment thumb, switch knob).
    static let thumbShadow = Color.black.opacity(0.16)
    static let thumbRing = Color.black.opacity(0.05)
    static let knobShadow = Color.black.opacity(0.3)
}

// MARK: - Popup opacity (Settings › Appearance)

extension DS {
    /// How opaque the correction popups are (card, bubble, island, toasts), 0 … 1. `popupOpacityDefault` is the
    /// standard glass; above it a solid `window` layer fades in over the glass (1 = solid), below it the glass
    /// itself fades out (0 = most transparent). Set on the main actor by `AppSettings.popupOpacity`.
    nonisolated(unsafe) static var popupOpacity: Double = popupOpacityDefault
    static let popupOpacityDefault = 0.5
    /// The glass layers' opacity at 0 %: enough blur and tint left to read the text.
    private static let popupGlassFloor = 0.35
    /// The island's fill at 0 %: white text stays readable over a light wallpaper.
    private static let popupHUDFloor = 0.55

    /// Opacity of the solid `window` layer over popup glass: 0 up to the default, 1 at 100 %.
    static func popupSolid(_ o: Double = popupOpacity) -> Double {
        let d = popupOpacityDefault
        return o <= d ? 0 : min(1, (o - d) / (1 - d))
    }

    /// Opacity of the popup glass (blur and tint): 1 from the default up, `popupGlassFloor` at 0 %.
    static func popupGlass(_ o: Double = popupOpacity) -> Double {
        let d = popupOpacityDefault
        return o >= d ? 1 : popupGlassFloor + (1 - popupGlassFloor) * max(0, o) / d
    }

    /// Alpha for the blur layer under a tint of `tintAlpha` faded to `glass`, so blur and tint together let
    /// exactly `1 − glass` of the backdrop through, like one layer at `glass`: (1 − b)(1 − glass·t) = 1 − glass.
    static func popupBlurAlpha(glass: Double, tintAlpha t: Double) -> Double {
        let g = min(1, max(0, glass)), cover = g * min(1, max(0, t))
        guard g < 1, cover < 1 else { return 1 }
        return max(0, 1 - (1 - g) / (1 - cover))
    }

    /// Alpha of a (possibly light/dark dynamic) color in the given SwiftUI appearance; 1 when it can't be read.
    static func alpha(of color: Color, colorScheme: ColorScheme? = nil) -> Double {
        let appearance: NSAppearance? = colorScheme.flatMap { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) }
        var out: Double = 1
        let resolve = {
            if let srgb = NSColor(color).usingColorSpace(.sRGB) {
                out = Double(srgb.alphaComponent)
            }
        }
        if let appearance {
            appearance.performAsCurrentDrawingAppearance(resolve)
        } else {
            resolve()
        }
        return out
    }

    /// Opacity of the island's dark fill: opaque from the default up, `popupHUDFloor` at 0 %.
    static func popupHUD(_ o: Double = popupOpacity) -> Double {
        let d = popupOpacityDefault
        return o >= d ? 1 : popupHUDFloor + (1 - popupHUDFloor) * max(0, o) / d
    }
}

// MARK: - Underline wave (Settings › Appearance)

extension DS {
    /// How curvy the wavy underline is, 0 (flattest, still wavy, the default) … 1 (the full wave). Set on
    /// the main actor by `AppSettings.underlineCurve`; read when underlines are drawn.
    nonisolated(unsafe) static var underlineCurve: Double = underlineCurveDefault
    static let underlineCurveDefault = 0.0

    /// Wave amplitude: 1.5 pt at 100 %, 0.4 pt at 0 % (never a straight line).
    static func waveAmplitude(_ c: Double = underlineCurve) -> CGFloat { 0.4 + 1.1 * CGFloat(min(1, max(0, c))) }
    /// Wavelength: 4 pt at 100 %, stretching to 6 pt at 0 % so a flat wave reads as gentle, not as fuzz.
    static func waveLength(_ c: Double = underlineCurve) -> CGFloat { 6 - 2 * CGFloat(min(1, max(0, c))) }
}

// MARK: - Color tone (Settings › Appearance)

/// How vivid the brand and category colors are. Brand tones stay in a unified orange hue across all four
/// presets, calibrated in both light and dark modes so white text (`DS.onAccent`) keeps ≥ 4.5:1 contrast.
enum ColorTone: String, CaseIterable, Identifiable, Sendable {
    case current, eased, muted, dusty

    var id: String { rawValue }

    var title: String {
        switch self {
        case .current: String(localized: "Vivid")
        case .eased: String(localized: "Eased")
        case .muted: String(localized: "Muted")
        case .dusty: String(localized: "Dusty")
        }
    }

    var detail: String {
        switch self {
        case .current: String(localized: "Full macOS colors.")
        case .eased: String(localized: "A touch calmer, same feel.")
        case .muted: String(localized: "Clearly softer, still bright.")
        case .dusty: String(localized: "Quiet, slightly greyed.")
        }
    }
}

extension DS {
    /// Brand and category colors of one tone.
    struct Palette {
        let brand, brand2, brandSoft: Color
        let catSpelling, catGrammar, catClarity, catPunctuation, catRewrite: Color
    }

    /// The tone in use. Set on the main actor by `AppSettings.colorTone`; read wherever a color is drawn.
    nonisolated(unsafe) static var tone: ColorTone = .muted

    static var palette: Palette { palettes[tone] ?? palettes[.current]! }

    static func palette(_ tone: ColorTone) -> Palette { palettes[tone] ?? palettes[.current]! }

    /// (light, dark) per token and tone. Every `brand` and `brand2` stop is ≥ 4.5:1 against `DS.onAccent` (white).
    private static let palettes: [ColorTone: Palette] = {
        typealias Pair = (UInt32, UInt32)
        func make(_ t: ColorTone, brand: Pair, brand2: Pair, spelling: Pair, grammar: Pair, clarity: Pair,
                  punctuation: Pair, rewrite: Pair) -> Palette {
            func c(_ name: String, _ p: Pair, _ a: (CGFloat, CGFloat) = (1, 1)) -> Color {
                dynamic("\(name).\(t.rawValue)", light: .hex(p.0, a.0), dark: .hex(p.1, a.1))
            }
            return Palette(brand: c("brand", brand), brand2: c("brand2", brand2),
                           brandSoft: c("brandSoft", brand, (0.14, 0.22)),
                           catSpelling: c("catSpelling", spelling), catGrammar: c("catGrammar", grammar),
                           catClarity: c("catClarity", clarity), catPunctuation: c("catPunctuation", punctuation),
                           catRewrite: c("catRewrite", rewrite))
        }
        return [
            .current: make(.current, brand: (0xB54600, 0xBF4B00), brand2: (0xC75000, 0xC85004),
                           spelling: (0xFF3B30, 0xFF453A), grammar: (0x007AFF, 0x0A84FF), clarity: (0xAF52DE, 0xBF5AF2),
                           punctuation: (0xFF9500, 0xFF9F0A), rewrite: (0x30B0C7, 0x40CBE0)),
            .eased: make(.eased, brand: (0xAE4C0F, 0xB75112), brand2: (0xBF5614, 0xC25616),
                         spelling: (0xF44E40, 0xF45548), grammar: (0x267DF0, 0x2C86F1), clarity: (0xAA5BD4, 0xBA64E7),
                         punctuation: (0xF79A38, 0xF7A33C), rewrite: (0x48AEC2, 0x58C9DB)),
            .muted: make(.muted, brand: (0xA6511E, 0xB05620), brand2: (0xB65B25, 0xB95C26),
                         spelling: (0xE5594B, 0xE55F51), grammar: (0x357CDE, 0x3B85E0), clarity: (0xA260C6, 0xB169D8),
                         punctuation: (0xEB9B4D, 0xECA451), rewrite: (0x56A9BA, 0x68C3D3)),
            .dusty: make(.dusty, brand: (0x9B552B, 0xA45B30), brand2: (0xAA6034, 0xAE6236),
                         spelling: (0xD25F51, 0xD36357), grammar: (0x3E78C9, 0x4480CB), clarity: (0x9761B5, 0xA66BC6),
                         punctuation: (0xDB995B, 0xDDA15F), rewrite: (0x5EA1AF, 0x71BBC8)),
        ]
    }()
}

// MARK: - Gradients

extension DS {
    /// Brand gradient: 135° (top-left → bottom-right), `brand2` → `brand`. Text on it is always white.
    static var brandGradient: LinearGradient {
        LinearGradient(colors: [brand2, brand], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    /// Horizontal variant used by thin bars (meter, download bar, current progress dot).
    static var brandGradientHorizontal: LinearGradient {
        LinearGradient(colors: [brand2, brand], startPoint: .leading, endPoint: .trailing)
    }
    /// App icon gradient (145°).
    static var appIconGradient: LinearGradient {
        LinearGradient(colors: [brand2, brand], startPoint: UnitPoint(x: 0.21, y: 0), endPoint: UnitPoint(x: 0.79, y: 1))
    }

    /// Model glyph gradients (§3), keyed by catalog model ID prefix.
    static func modelGradient(for modelID: String) -> LinearGradient {
        let pair: (UInt32, UInt32)
        switch modelID {
        // Apple's built-in model: a warm-to-violet gradient with a neutral glyph (`ModelGlyph`), never the Apple logo.
        case "apple": pair = (0xFF8A3D, 0x9B5CFF)
        case "deepseek": pair = (0x4D6BFE, 0x1F5EFF)
        default: pair = (0x8E8E93, 0x636366)
        }
        return LinearGradient(colors: [Color(nsColor: .hex(pair.0)), Color(nsColor: .hex(pair.1))],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - Shadows (§2.3)

/// One CSS box-shadow layer. SwiftUI shadows have no spread, so a negative spread is approximated by a
/// smaller radius (blur / 2) and a lower opacity; the result was compared with the screenshots by eye.
struct DSShadow {
    let color: Color
    let radius: CGFloat
    let x: CGFloat
    let y: CGFloat
}

extension DS {
    static let windowShadow: [DSShadow] = [
        DSShadow(color: dynamic("shadow1", light: .rgba(64, 30, 12, 0.28), dark: .rgba(0, 0, 0, 0.55)), radius: 30, x: 0, y: 26),
        DSShadow(color: dynamic("shadow2", light: .rgba(64, 30, 12, 0.18), dark: .rgba(0, 0, 0, 0.45)), radius: 9, x: 0, y: 8),
    ]
    static let islandShadow: [DSShadow] = [DSShadow(color: .black.opacity(0.45), radius: 16, x: 0, y: 14)]
    /// `0 4 12 -4 brand`
    static var primaryShadow: DSShadow { DSShadow(color: brand.opacity(0.7), radius: 4, x: 0, y: 3) }
    /// `0 8 20 -8 brand` (popover check button)
    static var checkButtonShadow: DSShadow { DSShadow(color: brand.opacity(0.7), radius: 7, x: 0, y: 6) }
}

extension View {
    func dsShadow(_ layers: [DSShadow]) -> some View {
        layers.reduce(AnyView(self)) { view, s in AnyView(view.shadow(color: s.color, radius: s.radius, x: s.x, y: s.y)) }
    }

    func dsShadow(_ s: DSShadow) -> some View {
        shadow(color: s.color, radius: s.radius, x: s.x, y: s.y)
    }
}

// MARK: - Typography (§2.4)

extension DS {
    enum Font {
        static let swap = SwiftUI.Font.system(size: 24, weight: .semibold)
        static let paneTitle = SwiftUI.Font.system(size: 20, weight: .bold)
        static let bubbleSuggestion = SwiftUI.Font.system(size: 19, weight: .semibold)
        static let island = SwiftUI.Font.system(size: 15)
        static let islandStrong = SwiftUI.Font.system(size: 15, weight: .semibold)
        static let toast = SwiftUI.Font.system(size: 13.5, weight: .medium)
        static let toastDetail = SwiftUI.Font.system(size: 13.5)
        static let body = SwiftUI.Font.system(size: 13)
        static let bodyMedium = SwiftUI.Font.system(size: 13, weight: .medium)
        static let bodySemibold = SwiftUI.Font.system(size: 13, weight: .semibold)
        static let link = SwiftUI.Font.system(size: 12.5)
        static let linkStrong = SwiftUI.Font.system(size: 12.5, weight: .semibold)
        static let small = SwiftUI.Font.system(size: 12, weight: .medium)
        static let chip = SwiftUI.Font.system(size: 12, weight: .semibold)
        static let caption = SwiftUI.Font.system(size: 11.5)
        static let pill = SwiftUI.Font.system(size: 11.5, weight: .semibold)
        static let kbd = SwiftUI.Font.system(size: 11, weight: .medium)
        static let footnote = SwiftUI.Font.system(size: 11)
    }

    /// Line spacing (extra points) for ~1.4 line height at 13 pt, and 1.45 for reason lines.
    static let bodyLineSpacing: CGFloat = 5
    static let reasonLineSpacing: CGFloat = 6
}

// MARK: - Radii and spacing (§2.5)

extension DS {
    enum Radius {
        static let island: CGFloat = 26
        static let popover: CGFloat = 24
        static let card: CGFloat = 22
        static let bubble: CGFloat = 18
        static let window: CGFloat = 18
        static let tile: CGFloat = 16
        static let group: CGFloat = 14
        static let suggestion: CGFloat = 12
        static let highlight: CGFloat = 10
        static let field: CGFloat = 9
        static let glyph: CGFloat = 9
        static let row: CGFloat = 8
        static let link: CGFloat = 6
        static let iconSquare: CGFloat = 6
        static let kbd: CGFloat = 5
        static let underline: CGFloat = 5
    }

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
    }
}

// MARK: - Accessibility display settings (§11)

extension DS {
    enum A11y {
        #if DEBUG
        /// DEBUG launch flags that force the display settings, so the gallery and the demo popups can be
        /// checked without changing System Settings › Accessibility on the test Mac.
        static let forceReduceMotion = CommandLine.arguments.contains("--reduce-motion")
        static let forceIncreaseContrast = CommandLine.arguments.contains("--increase-contrast")
        static let forceDifferentiateWithoutColor = CommandLine.arguments.contains("--differentiate-without-color")
        #else
        static let forceReduceMotion = false
        static let forceIncreaseContrast = false
        static let forceDifferentiateWithoutColor = false
        #endif

        /// Increase Contrast, for AppKit drawing (SwiftUI views use `\.colorSchemeContrast`, see `isIncreased`).
        @MainActor static var increaseContrast: Bool {
            forceIncreaseContrast || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        }
    }
}

extension ColorSchemeContrast {
    /// Increase Contrast is on (or forced by the DEBUG `--increase-contrast` flag).
    var isIncreased: Bool { self == .increased || DS.A11y.forceIncreaseContrast }
}

// MARK: - Motion (§2.6)

extension DS {
    enum Motion {
        /// `NSWorkspace` Reduce Motion setting; read each time so a change applies without a relaunch.
        @MainActor static var reduceMotion: Bool {
            A11y.forceReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }

        static let fade = Animation.easeOut(duration: 0.15)
        /// Card, bubble, toasts, popover appear.
        static let popInSpring = Animation.spring(response: 0.30, dampingFraction: 0.78)
        static let glassSpring = Animation.spring(response: 0.28, dampingFraction: 0.82)
        static let islandInCurve = Animation.timingCurve(0.2, 1.3, 0.4, 1, duration: 0.45)
        static let islandExpand = Animation.timingCurve(0.3, 1.1, 0.4, 1, duration: 0.32)
        static let switchKnob = Animation.timingCurve(0.3, 1.4, 0.5, 1, duration: 0.22)
        static let appliedFlashDuration: TimeInterval = 1.4
        /// Card or bubble gliding from one word to the next: a soft ease-out (quint) that slows into place.
        static let glideDuration: TimeInterval = 0.34
        static let glideControlPoints: (Float, Float, Float, Float) = (0.22, 1, 0.36, 1)
        /// The popup's content changing as it glides: a quick cross-fade of the words, colors and layout.
        static let morph = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.3)
        static let wave = Animation.easeInOut(duration: 0.45).repeatForever(autoreverses: true)
        static let waveStagger: TimeInterval = 0.15
        static let spinner = Animation.linear(duration: 0.7).repeatForever(autoreverses: false)
        static let menuPulse = Animation.easeInOut(duration: 0.5).repeatForever(autoreverses: true)

        /// `popIn`, or a plain fade with Reduce Motion.
        @MainActor static var popIn: Animation { reduceMotion ? fade : popInSpring }
        /// `islandIn`, or a plain fade with Reduce Motion.
        @MainActor static var islandIn: Animation { reduceMotion ? fade : islandInCurve }
        /// Applied-word flash, or none with Reduce Motion.
        @MainActor static var appliedFlash: Animation? { reduceMotion ? nil : .easeOut(duration: appliedFlashDuration) }
    }
}

/// `popIn` transition: from opacity 0, y −6, scale .96 (fade only with Reduce Motion).
struct PopInModifier: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        let move = active && !DS.Motion.reduceMotion
        content.opacity(active ? 0 : 1).scaleEffect(move ? 0.96 : 1).offset(y: move ? -6 : 0)
    }
}

extension AnyTransition {
    @MainActor static var dsPopIn: AnyTransition {
        DS.Motion.reduceMotion ? .opacity
            : .modifier(active: PopInModifier(active: true), identity: PopInModifier(active: false))
    }
}

// MARK: - NSColor helpers (Design/ only)

extension NSColor {
    static func hex(_ rgb: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }

    static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
    }
}
