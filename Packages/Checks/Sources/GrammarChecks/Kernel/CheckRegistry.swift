import Foundation
import GrammarCore

/// What decides which checks run: the user's switches, the app's mode, and what may leave the Mac.
public struct CheckGate: Equatable, Sendable {
    /// Checks the user turned on (Settings › Writing › Checks).
    public var enabled: Set<CheckID>
    /// The focused app's mode (`AppRules`): Off runs nothing, Manual only on demand.
    public var appMode: AppMode
    /// Providers the user allowed text to go to, with a key saved ("deepseek", …).
    public var allowedProviders: Set<String>
    /// The run was asked for (⌃⌥G, a panel button) rather than started by typing.
    public var onDemand: Bool

    public init(enabled: Set<CheckID>, appMode: AppMode = .on, allowedProviders: Set<String> = [], onDemand: Bool = false) {
        self.enabled = enabled
        self.appMode = appMode
        self.allowedProviders = allowedProviders
        self.onDemand = onDemand
    }
}

/// Every check Grammar knows, and the rule for which of them run. The rule is the only place that reads a check's
/// descriptor to decide: no check decides for itself, and the app never names a check to skip it.
public struct CheckRegistry: Sendable {
    public private(set) var checks: [any Check]

    public init(_ checks: [any Check] = []) { self.checks = checks }

    public mutating func register(_ check: any Check) {
        checks.removeAll { $0.descriptor.id == check.descriptor.id }
        checks.append(check)
    }

    public func check(_ id: CheckID) -> (any Check)? { checks.first { $0.descriptor.id == id } }

    public var descriptors: [CheckDescriptor] { checks.map(\.descriptor) }

    /// The checks that may run under `gate`, highest priority first.
    public func runnable(_ gate: CheckGate) -> [any Check] {
        checks.filter { Self.allows($0.descriptor, gate) }.sorted { $0.descriptor.priority > $1.descriptor.priority }
    }

    /// The rule. A check runs when it is turned on, the app isn't Off, typing only starts as-you-type checks (and
    /// none in a Manual app), and text leaves the Mac only to a provider the user allowed.
    public static func allows(_ d: CheckDescriptor, _ gate: CheckGate) -> Bool {
        guard gate.enabled.contains(d.id), gate.appMode != .off else { return false }
        if !gate.onDemand {
            guard d.trigger == .asYouType, gate.appMode != .manual else { return false }
        }
        if case .sendsTo(let provider) = d.privacy, !gate.allowedProviders.contains(provider) { return false }
        return true
    }
}
