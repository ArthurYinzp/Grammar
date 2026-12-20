import AppKit
import GrammarCore
import SwiftUI

/// Onboarding window content: one page per step, and a footer with the step dots, Back and the main button.
struct OnboardingRootView: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var settings: AppSettings
    var body: some View {
        VStack(spacing: 0) {
            page
                .id(model.step)
                .transition(DS.Motion.reduceMotion ? .opacity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(x: 24)), removal: .opacity))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            DSSeparator()
            footer
        }
        .frame(width: OnboardingWindowController.size.width, height: OnboardingWindowController.size.height)
        .background(DS.window)
        .overlay(alignment: .bottom) {
            if let t = model.message {
                ToastView(kind: t.kind, title: t.title)
                    .environment(\.dsGlassBlending, .withinWindow)
                    .padding(.bottom, 76)
                    .transition(.dsPopIn)
                    .id(t.id)
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder private var page: some View {
        switch model.step {
        case .welcome: WelcomePage(settings: settings)
        case .model: ModelPage(model: model)
        case .access: AccessPage(model: model)
        case .tryIt: TryPage(model: model, settings: settings)
        case .popup: PopupStylePage(settings: settings)
        case .done: DonePage(model: model, settings: settings)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            ProgressDots(dots: OnboardingStep.allCases.map { s in
                s == model.step ? .current : s.rawValue < model.step.rawValue ? .applied : .pending
            })
            .accessibilityElement()
            .accessibilityLabel("Step \(model.step.rawValue + 1) of \(OnboardingStep.allCases.count)")
            Spacer()
            if model.step != .welcome {
                Button("Back") { model.back() }.buttonStyle(.dsGhost)
            }
            mainButton
        }
        .padding(.horizontal, 28)
        .frame(height: 64)
    }

    @ViewBuilder private var mainButton: some View {
        switch model.step {
        case .welcome:
            Button("Get Started") { model.next() }
                .buttonStyle(.dsPrimary)
                .keyboardShortcut(.defaultAction)
        case .model:
            next(ready: modelChosen)
        case .access:
            // No way forward without the permission: nothing works without it (design_code.md §8.8).
            if model.trusted {
                Button("Continue") { model.next() }
                    .buttonStyle(.dsPrimary)
                    .keyboardShortcut(.defaultAction)
            } else {
                Text("Waiting for Accessibility access…")
                    .font(DS.Font.footnote)
                    .foregroundStyle(DS.textSecondary)
            }
        case .tryIt:
            // No Return shortcut here: Return belongs to the sample text field.
            Button("Continue") { model.next() }.buttonStyle(.dsPrimary)
        case .popup:
            Button("Continue") { model.next() }
                .buttonStyle(.dsPrimary)
                .keyboardShortcut(.defaultAction)
        case .done:
            Button("Finish") { model.actions.finish() }
                .buttonStyle(.dsPrimary)
                .keyboardShortcut(.defaultAction)
        }
    }

    /// "Continue" once the step is done; until then a quieter "Skip for now".
    @ViewBuilder private func next(ready: Bool) -> some View {
        if ready {
            Button("Continue") { model.next() }
                .buttonStyle(.dsPrimary)
                .keyboardShortcut(.defaultAction)
        } else {
            Button("Skip for now") { model.next() }.buttonStyle(.dsSecondary)
        }
    }

    /// Apple's model answers, or a DeepSeek key is saved.
    private var modelChosen: Bool { model.engine.isReady }
}

// MARK: - Shared pieces

/// Page title block: a 44 pt colored icon square and a 22 pt bold title.
struct PageHeader: View {
    let symbol: String
    let color: UInt32
    let title: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            let square = RoundedRectangle(cornerRadius: 11, style: .continuous)
            square.fill(Color(nsColor: .hex(color)))
                .overlay(InnerTopHighlight(shape: square, color: .white.opacity(0.3)))
                .overlay(Image(systemName: symbol).font(.system(size: 21, weight: .semibold)).foregroundStyle(DS.onAccent))
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(DS.text)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .padding(.bottom, 22)
    }
}

/// A page's padding: below the title bar, 44 pt at the sides.
private struct PageBody<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(EdgeInsets(top: 48, leading: 44, bottom: 16, trailing: 44))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A numbered instruction: brand-tinted number circle and text.
private struct NumberedStep: View {
    let number: Int
    let text: String
    var done = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            ZStack {
                Circle().fill(done ? DS.ok.opacity(0.16) : DS.brandSoft)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(DS.ok)
                } else {
                    Text("\(number)").font(.system(size: 11.5, weight: .bold)).foregroundStyle(DS.brand)
                }
            }
            .frame(width: 22, height: 22)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(text)
                .font(DS.Font.body)
                .foregroundStyle(DS.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A rounded box with the settings group look.
struct Box<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.group, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(DS.group))
            .overlay(shape.strokeBorder(DS.separator, lineWidth: 0.5))
    }
}

private struct StatusLine: View {
    enum Kind { case ok, waiting, warning, plain }
    let kind: Kind
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            switch kind {
            case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.ok)
            case .waiting: DSSpinner()
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.catPunctuation)
            case .plain: EmptyView()
            }
            Text(text)
                .font(kind == .ok ? DS.Font.bodySemibold : DS.Font.body)
                .foregroundStyle(kind == .ok ? DS.text : DS.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 14))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 1. Welcome

private struct WelcomePage: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            AppIconView(size: 84)
                .padding(.top, 52)
            Text("Welcome to Grammar")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(DS.text)
                .padding(.top, 18)
                .accessibilityAddTraits(.isHeader)
            Text("Spelling and grammar fixes in the apps you already use.\nYour text stays on this Mac.")
                .font(.system(size: 14))
                .foregroundStyle(DS.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 16) {
                feature("text.badge.checkmark", 0x0A84FF, String(localized: "Underlines in any app"),
                        String(localized: "Mail, Notes, Slack, browsers and more. Click an underline to see the fix."))
                feature("keyboard", 0xFF375F, String(localized: "One shortcut"),
                        String(localized: "Press \(settings.hotkey.display) to check the field you're typing in, or just the selected text."))
                feature("lock.shield", 0x30B850, String(localized: "Private by design"),
                        String(localized: "Apple Intelligence checks spelling and basic grammar on this Mac. Optionally add DeepSeek or your own Ollama server for deeper review."))
            }
            .frame(maxWidth: 440, alignment: .leading)
            .padding(.top, 34)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 44)
    }

    private func feature(_ symbol: String, _ color: UInt32, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 13) {
            let square = RoundedRectangle(cornerRadius: 8, style: .continuous)
            square.fill(Color(nsColor: .hex(color)))
                .overlay(InnerTopHighlight(shape: square, color: .white.opacity(0.3)))
                .overlay(Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(DS.onAccent))
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DS.Font.bodySemibold).foregroundStyle(DS.text)
                Text(text).font(DS.Font.body).foregroundStyle(DS.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 2. Accessibility

private struct AccessPage: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        PageBody {
            PageHeader(symbol: "accessibility", color: 0x0A84FF, title: String(localized: "Allow Accessibility access"))
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 13) {
                    NumberedStep(number: 1, text: String(localized: "Click Open System Settings."), done: model.askedForAccess || model.trusted)
                    NumberedStep(number: 2, text: String(localized: "Turn on Grammar in the Accessibility list. macOS may ask for your password."),
                                 done: model.trusted)
                    NumberedStep(number: 3, text: String(localized: "Come back here. This page updates by itself."), done: model.trusted)
                    Group {
                        if model.trusted {
                            StatusLine(kind: .ok, text: String(localized: "Access allowed"))
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                Button { model.actions.openAccessibility() } label: {
                                    DSLabel("Open System Settings", systemImage: "gearshape")
                                }
                                .buttonStyle(.dsPrimary)
                                .fixedSize()
                                if model.askedForAccess { StatusLine(kind: .waiting, text: String(localized: "Waiting for access…")) }
                            }
                        }
                    }
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SettingsMock(trusted: model.trusted)
                    .frame(width: 236)
            }
            Spacer(minLength: 12)
            if model.askedForAccess && !model.trusted {
                Box(padding: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Not working?").font(DS.Font.bodySemibold).foregroundStyle(DS.text)
                        Text("Grammar isn't in the list: click +, then choose Grammar. The switch is on but this page doesn't change: select Grammar, remove it with −, and add it again.")
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Show Grammar in Finder") { model.actions.revealApp() }
                            .buttonStyle(.dsLinkStrong)
                            .padding(.leading, -6)
                    }
                }
                .padding(.bottom, 10)
            }
        }
    }
}

/// A small drawing of System Settings › Privacy & Security › Accessibility with Grammar's switch.
private struct SettingsMock: View {
    let trusted: Bool
    @State private var pulse = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) { c in
                    Circle().fill(Color(nsColor: .hex(c))).frame(width: 8, height: 8)
                }
            }
            .padding(.bottom, 10)
            HStack(spacing: 4) {
                Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                Text("Accessibility").font(.system(size: 12, weight: .bold))
            }
            .foregroundStyle(DS.text)
            .padding(.bottom, 8)
            VStack(spacing: 0) {
                row(icon: AnyView(Image(systemName: "app.dashed").font(.system(size: 15)).foregroundStyle(DS.textTertiary)),
                    name: String(localized: "Other app"), on: true, highlight: false)
                DSSeparator()
                row(icon: AnyView(AppIconView(size: 18)), name: "Grammar", on: trusted, highlight: !trusted)
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(DS.group))
            HStack(spacing: 10) {
                Text("+").font(.system(size: 13, weight: .medium))
                Text("−").font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(DS.textSecondary)
            .padding(.top, 6)
            .padding(.leading, 4)
        }
        .padding(12)
        .background(shape.fill(DS.field))
        .overlay(shape.strokeBorder(DS.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.08), radius: 8, x: 0, y: 4)
        .accessibilityElement()
        .accessibilityLabel(trusted ? String(localized: "Grammar is turned on in the Accessibility list")
                            : String(localized: "Turn on the switch next to Grammar in the Accessibility list"))
        .onAppear {
            guard !DS.Motion.reduceMotion else { return }
            withAnimation(DS.Motion.menuPulse.speed(0.5)) { pulse = true }
        }
    }

    private func row(icon: AnyView, name: String, on: Bool, highlight: Bool) -> some View {
        HStack(spacing: 8) {
            icon.frame(width: 18, height: 18)
            Text(name).font(.system(size: 12, weight: highlight ? .semibold : .regular)).foregroundStyle(DS.text)
            Spacer(minLength: 0)
            Toggle(isOn: .constant(on)) { EmptyView() }
                .toggleStyle(.dsSwitch)
                .scaleEffect(0.8)
                .allowsHitTesting(false)
                .overlay {
                    if highlight {
                        Capsule().strokeBorder(DS.brand, lineWidth: 2)
                            .frame(width: 38, height: 24)
                            .opacity(pulse ? 1 : 0.25)
                    }
                }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

// MARK: - 3. Model

private struct ModelPage: View {
    @ObservedObject var model: OnboardingModel
    @State private var keyDraft = ""
    @State private var keyError: String?

    private let provider = CloudProvider.deepSeek

    var body: some View {
        PageBody {
            PageHeader(symbol: "cpu", color: 0xAF52DE, title: String(localized: "Apple Intelligence + DeepSeek"))
            VStack(spacing: 10) {
                appleCard
                deepSeekCard
            }
            Spacer(minLength: 0)
        }
    }

    private var appleCard: some View {
        let a = model.appleModel
        return Box {
            HStack(spacing: 14) {
                ModelGlyph(modelID: AppleIntelligence.id, initial: "A", size: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .opacity(a.isAvailable ? 1 : 0.5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppleModel.displayName).font(DS.Font.bodySemibold).foregroundStyle(DS.text)
                    Text(a.isAvailable ? String(localized: "Built into macOS · no download · on this Mac")
                                       : AppleModel.unavailableMessage(a))
                        .font(DS.Font.caption)
                        .foregroundStyle(a.isAvailable ? DS.textSecondary : DS.catPunctuation)
                        .fixedSize(horizontal: false, vertical: true)
                    if a == .notEnabled {
                        Button("Open System Settings", action: model.actions.openAppleSettings).buttonStyle(.dsLink).padding(.leading, -6)
                    }
                }
                Spacer(minLength: 0)
                if a.isAvailable { Pill("Ready", kind: .success) }
            }
        }
    }

    private var deepSeekCard: some View {
        Box {
            HStack(spacing: 14) {
                ModelGlyph(modelID: "deepseek", initial: "D", size: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    Text("DeepSeek").font(DS.Font.bodySemibold).foregroundStyle(DS.text)
                    if model.hasKey {
                        Text("Key saved in your Keychain").font(DS.Font.caption).foregroundStyle(DS.textSecondary)
                    } else {
                        HStack(spacing: 8) {
                            SecureField(provider.keyPlaceholder, text: $keyDraft)
                                .textFieldStyle(.plain)
                                .font(DS.Font.body)
                                .foregroundStyle(DS.text)
                                .padding(.horizontal, 8)
                                .frame(width: 240, height: 26)
                                .background(RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous).fill(DS.control))
                                .onSubmit(saveKey)
                                .accessibilityLabel("DeepSeek API key")
                            Button("Save", action: saveKey)
                                .buttonStyle(.ds(.primary, small: true))
                                .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if let keyError {
                            Text(keyError).font(DS.Font.caption).foregroundStyle(DS.catSpelling)
                        } else {
                            Link("Get a key at \(provider.keysPage.host() ?? provider.name)", destination: provider.keysPage)
                                .font(DS.Font.caption)
                                .foregroundStyle(DS.brand)
                        }
                    }
                }
                Spacer(minLength: 0)
                if model.hasKey { Pill("Ready", kind: .success) }
            }
        }
    }

    private func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = provider.keyProblem(key) { keyError = problem; return }
        if let error = model.actions.saveKey(key) { keyError = error; return }
        keyDraft = ""
        keyError = nil
    }
}

// MARK: - 4. Try it

private struct TryPage: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var settings: AppSettings
    @State private var sample = OnboardingModel.sample
    @State private var task: Task<Void, Never>?

    var body: some View {
        PageBody {
            PageHeader(symbol: "text.badge.checkmark", color: 0xFF375F, title: String(localized: "Try it"))
            editor
            HStack(spacing: 12) {
                Button { check() } label: { DSLabel("Check", systemImage: "checkmark") }
                    .buttonStyle(.dsPrimary)
                    .disabled(!model.engine.isReady || model.tryState == .checking
                              || sample.rangeOfCharacter(from: .letters) == nil)
                engineLine
            }
            .padding(.top, 10)
            result.padding(.top, 12)
            Spacer(minLength: 10)
            Box(padding: 0) {
                VStack(spacing: 0) {
                    SettingsRow("Now in any app") {
                        KeyField(glyphs: settings.hotkey.glyphs)
                    }
                    SettingsDivider()
                    SettingsRow("Practice note") {
                        Button("Open in TextEdit") { model.actions.openPractice() }.buttonStyle(.ds(.secondary, small: true))
                    }
                }
            }
        }
        .onDisappear { task?.cancel() }
    }

    private var editor: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return TextField("Type a sentence", text: $sample, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .lineLimit(2...4)
            .lineSpacing(3)
            .foregroundStyle(DS.text)
            .padding(12)
            .background(shape.fill(DS.field))
            .overlay(shape.strokeBorder(DS.separator, lineWidth: 0.5))
            .onSubmit { if model.engine.isReady { check() } }
            .onChange(of: sample) { _, _ in if case .done = model.tryState { model.tryState = .idle } }
            .accessibilityLabel("Sample text")
    }

    @ViewBuilder private var engineLine: some View {
        switch model.engine {
        case .ready(let name, let cloud):
            if model.tryState == .checking {
                StatusLine(kind: .waiting, text: String(localized: "Checking with \(name)…"))
            } else {
                PrivacyLine(text: cloud ? String(localized: "Sent to \(name) (cloud)") : String(localized: "On this Mac · \(name)"),
                            symbol: cloud ? "cloud" : "lock")
            }
        case .unavailable(let msg):
            HStack(spacing: 8) {
                StatusLine(kind: .warning, text: msg)
                Button("Set up") { model.go(.model) }.buttonStyle(.dsLinkStrong)
            }
        }
    }

    @ViewBuilder private var result: some View {
        switch model.tryState {
        case .idle, .checking:
            EmptyView()
        case .failed(let msg):
            StatusLine(kind: .warning, text: String(localized: "Check failed: \(msg)"))
        case .done(let text, let edits, let seconds):
            if edits.isEmpty {
                StatusLine(kind: .ok, text: String(localized: "No mistakes found ·") + " " + String(format: "%.1f s", seconds))
            } else {
                Box(padding: 12) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(Self.underlined(text, edits))
                            .font(.system(size: 15))
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                        FlowChips(edits: edits, text: text)
                        Text(Self.resultLine(count: edits.count, seconds: seconds))
                            .font(DS.Font.caption)
                            .foregroundStyle(DS.textSecondary)
                    }
                }
            }
        }
    }

    /// "2 fixes in 1.4 s. In other apps …", one string per form for translators.
    static func resultLine(count: Int, seconds: Double) -> String {
        let secs = String(format: "%.1f", seconds)
        return count == 1
            ? String(localized: "\(count) fix in \(secs) s. In other apps these show as underlines; click one to apply it.")
            : String(localized: "\(count) fixes in \(secs) s. In other apps these show as underlines; click one to apply it.")
    }

    private func check() {
        let text = sample
        task?.cancel()
        model.tryState = .checking
        let started = Date()
        task = Task { @MainActor in
            do {
                let edits = try await model.actions.tryCheck(text)
                guard !Task.isCancelled else { return }
                model.tryState = .done(text: text, edits: edits, seconds: Date().timeIntervalSince(started))
            } catch {
                guard !Task.isCancelled else { return }
                model.tryState = .failed(error.localizedDescription)
            }
        }
    }

    /// The text with each fix underlined in its category color.
    static func underlined(_ text: String, _ edits: [Edit]) -> AttributedString {
        var a = AttributedString(text)
        a.foregroundColor = DS.text
        for e in edits where e.range.length > 0 {
            guard let r = Range(e.range, in: text), let ar = Range(r, in: a) else { continue }
            let color = FixClassifier.classify(e, in: text).color
            a[ar].underlineStyle = Text.LineStyle(pattern: .solid, color: color)
            a[ar].backgroundColor = color.opacity(0.12)
        }
        return a
    }
}

/// The fixes of the sample as "category · old → new" chips, wrapped.
private struct FlowChips: View {
    let edits: [Edit]
    let text: String

    var body: some View {
        WrapLayout(spacing: 6) {
            ForEach(edits.indices, id: \.self) { i in
                let e = edits[i]
                let cat = FixClassifier.classify(e, in: text)
                HStack(spacing: 5) {
                    Circle().fill(cat.color).frame(width: 7, height: 7)
                    swap(e)
                }
                .font(DS.Font.small)
                .padding(EdgeInsets(top: 3, leading: 7, bottom: 3, trailing: 9))
                .background(Capsule().fill(cat.color.opacity(0.12)))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(cat.title): \(e.original) to \(e.replacement)")
            }
        }
    }

    @ViewBuilder private func swap(_ e: Edit) -> some View {
        let old = e.original.trimmingCharacters(in: .whitespaces)
        let new = e.replacement.trimmingCharacters(in: .whitespaces)
        if old.isEmpty {
            Text("+ " + new).foregroundStyle(DS.text)
        } else if new.isEmpty {
            Text(old).strikethrough().foregroundStyle(DS.textSecondary)
        } else {
            (Text(old).foregroundColor(DS.textSecondary) + Text(" → ").foregroundColor(DS.textTertiary)
                + Text(new).foregroundColor(DS.text).fontWeight(.semibold))
        }
    }
}

/// Lays out views left to right, wrapping to a new line when the row is full.
private struct WrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += line + spacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += line + spacing
                x = bounds.minX
                line = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

// MARK: - 5. Popup style

/// The correction popup: a live preview of the picked style, and the three styles to pick from.
private struct PopupStylePage: View {
    @ObservedObject var settings: AppSettings
    var body: some View {
        PageBody {
            PageHeader(symbol: "rectangle.on.rectangle", color: 0xFF9F0A, title: String(localized: "Choose how fixes appear"))
            PopupPreview(style: settings.popupStyle, reasons: settings.explainFixes)
                .dsShadow(DS.windowShadow)
            HStack(spacing: 10) {
                ForEach(PopupStyle.allCases, id: \.self) { s in
                    StyleChoice(style: s, selected: s == settings.popupStyle) { settings.popupStyle = s }
                }
            }
            .padding(.top, 16)
        }
    }
}

private struct StyleChoice: View {
    let style: PopupStyle
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.suggestion, style: .continuous)
        Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                RadioDot(isOn: selected).padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(style.title).font(DS.Font.bodySemibold).foregroundStyle(DS.text)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(hovering && !selected ? DS.hover : DS.group))
            .overlay(shape.strokeBorder(selected ? DS.brand : DS.separator, lineWidth: selected ? 2 : 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(style.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - 6. Done

private struct DonePage: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var settings: AppSettings
    @ObservedObject private var updates = UpdateController.shared

    var body: some View {
        PageBody {
            PageHeader(symbol: "checkmark", color: 0x30B850, title: String(localized: "You're all set"))
            if !missing.isEmpty {
                Box(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(missing.indices, id: \.self) { i in
                            if i > 0 { SettingsDivider() }
                            missing[i]
                        }
                    }
                }
                .padding(.bottom, 16)
            }
            Box(padding: 0) {
                VStack(spacing: 0) {
                    SettingsRow("Underline mistakes as I type") {
                        SettingsSwitch(isOn: $settings.underlineAsYouType, label: String(localized: "Underline mistakes as I type"))
                    }
                    SettingsDivider()
                    SettingsRow("Launch at login") {
                        SettingsSwitch(isOn: launchBinding, label: String(localized: "Launch at login"))
                    }
                    // Official builds only. On from the start, so it is said here, before the first check.
                    if updates.isEnabled {
                        SettingsDivider()
                        SettingsRow(UpdateText.automaticChecks) {
                            SettingsSwitch(isOn: $updates.automaticChecks, label: UpdateText.automaticChecks)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// Rows for what still keeps checks from working.
    private var missing: [AnyView] {
        var rows: [AnyView] = []
        if !model.trusted {
            rows.append(AnyView(SettingsRow("Accessibility access is off") {
                Button("Allow…") { model.go(.access) }.buttonStyle(.ds(.primary, small: true))
            }))
        }
        if case .unavailable = model.engine {
            rows.append(AnyView(SettingsRow(String(localized: "Nothing can check yet")) {
                Button("Set up…") { model.go(.model) }.buttonStyle(.ds(.primary, small: true))
            }))
        }
        return rows
    }

    private var launchBinding: Binding<Bool> {
        Binding(get: { model.launchAtLogin }, set: { on in
            if let error = model.actions.setLaunchAtLogin(on) { model.showMessage(.warning, error) }
        })
    }
}

extension OnboardingModel {
    /// The "Try it" sample: a few common mistakes the default models fix.
    static let sample = "Their going to the libary tomorow, but she dont know were it is."
}
