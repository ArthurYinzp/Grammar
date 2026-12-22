import CryptoKit
import Foundation

/// Privacy-preserving, persistent 4-level suppression store (modeled on Grammarly's feedback model):
/// 1. **Ignore once** — SHA-256 fingerprint of a narrow local context window (±32 UTF-16 units), original,
///    and replacement. Editing elsewhere in a long sentence will not resurrect the ignored suggestion,
///    and **no plaintext user prose is persisted**.
/// 2. **Mute rule** — disables a specific `ruleID` globally ("Turn off suggestions like this").
/// 3. **Mute category in app** — disables a `FixCategory` within a specific app bundle ID (e.g. Clarity in Slack).
/// 4. **Add to dictionary** — handled by `PersonalDictionary` alongside this store.
public struct SuppressionStore: Codable, Equatable, Sendable {
    public var instanceCapacity: Int
    /// FIFO-ordered SHA-256 hashes of ignored instances.
    public private(set) var ignoredOrder: [String] = []
    /// O(1) lookup index mirroring `ignoredOrder` (derived on decode, not serialized).
    private var ignoredSet: Set<String> = []
    /// Muted `ruleID` values (e.g. `"email-tone/hope-email-finds-well"`, `"advanced:clarity"`).
    public private(set) var mutedRules: Set<String> = []
    /// Bundle ID → muted category raw values.
    public private(set) var mutedCategoriesByApp: [String: Set<String>] = [:]

    private static let windowRadius = 32

    private enum CodingKeys: String, CodingKey {
        case instanceCapacity, ignoredOrder, mutedRules, mutedCategoriesByApp
    }

    public init(instanceCapacity: Int = 1000) {
        self.instanceCapacity = max(50, instanceCapacity)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instanceCapacity = max(50, try c.decodeIfPresent(Int.self, forKey: .instanceCapacity) ?? 1000)
        ignoredOrder = try c.decodeIfPresent([String].self, forKey: .ignoredOrder) ?? []
        ignoredSet = Set(ignoredOrder)
        mutedRules = try c.decodeIfPresent(Set<String>.self, forKey: .mutedRules) ?? []
        mutedCategoriesByApp = try c.decodeIfPresent([String: Set<String>].self, forKey: .mutedCategoriesByApp) ?? [:]
    }

    public var isEmpty: Bool {
        ignoredOrder.isEmpty && mutedRules.isEmpty && mutedCategoriesByApp.isEmpty
    }

    public var ignoredCount: Int { ignoredOrder.count }

    // MARK: - Ignore once

    public mutating func ignoreInstance(_ edit: Edit, in text: String) {
        guard let hash = Self.fingerprint(edit, in: text), ignoredSet.insert(hash).inserted else { return }
        ignoredOrder.append(hash)
        if ignoredOrder.count > instanceCapacity {
            let drop = ignoredOrder.count - instanceCapacity
            for old in ignoredOrder.prefix(drop) { ignoredSet.remove(old) }
            ignoredOrder.removeFirst(drop)
        }
    }

    public func isInstanceIgnored(_ edit: Edit, in text: String) -> Bool {
        guard !ignoredSet.isEmpty, let hash = Self.fingerprint(edit, in: text) else { return false }
        return ignoredSet.contains(hash)
    }

    public mutating func clearIgnoredInstances() {
        ignoredOrder.removeAll()
        ignoredSet.removeAll()
    }

    // MARK: - Mute rule

    public mutating func muteRule(_ ruleID: String) {
        let trimmed = ruleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutedRules.insert(trimmed)
    }

    public mutating func unmuteRule(_ ruleID: String) {
        mutedRules.remove(ruleID)
    }

    public func isRuleMuted(_ ruleID: String?) -> Bool {
        guard let ruleID, !mutedRules.isEmpty else { return false }
        return mutedRules.contains(ruleID)
    }

    // MARK: - Mute category per app

    public mutating func muteCategory(_ category: FixCategory, in bundleID: String) {
        guard !bundleID.isEmpty else { return }
        mutedCategoriesByApp[bundleID, default: []].insert(category.rawValue)
    }

    public mutating func unmuteCategory(_ category: FixCategory, in bundleID: String) {
        mutedCategoriesByApp[bundleID]?.remove(category.rawValue)
        if mutedCategoriesByApp[bundleID]?.isEmpty == true {
            mutedCategoriesByApp.removeValue(forKey: bundleID)
        }
    }

    public func isCategoryMuted(_ category: FixCategory, in bundleID: String?) -> Bool {
        guard let bundleID, let set = mutedCategoriesByApp[bundleID] else { return false }
        return set.contains(category.rawValue)
    }

    public func mutedCategories(in bundleID: String) -> Set<FixCategory> {
        guard let set = mutedCategoriesByApp[bundleID] else { return [] }
        return Set(set.compactMap(FixCategory.init(rawValue:)))
    }

    public mutating func resetAll() {
        ignoredOrder.removeAll()
        ignoredSet.removeAll()
        mutedRules.removeAll()
        mutedCategoriesByApp.removeAll()
    }

    // MARK: - Unified check

    public func shouldSuppress(
        edit: Edit,
        category: FixCategory? = nil,
        ruleID: String? = nil,
        in text: String,
        bundleID: String? = nil
    ) -> Bool {
        if isRuleMuted(ruleID) { return true }
        if let category, isCategoryMuted(category, in: bundleID) { return true }
        if isInstanceIgnored(edit, in: text) { return true }
        return false
    }

    // MARK: - Fingerprinting (no plaintext stored)

    static func fingerprint(_ edit: Edit, in text: String) -> String? {
        let ns = text as NSString
        let r = edit.range
        guard r.location >= 0, NSMaxRange(r) <= ns.length else { return nil }
        let leftStart = max(0, r.location - windowRadius)
        let rightEnd = min(ns.length, NSMaxRange(r) + windowRadius)
        let left = ns.substring(with: NSRange(location: leftStart, length: r.location - leftStart))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let right = ns.substring(with: NSRange(location: NSMaxRange(r), length: rightEnd - NSMaxRange(r)))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let sep = "\u{1F}"
        let payload = left + sep + edit.original + sep + edit.replacement + sep + right
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
