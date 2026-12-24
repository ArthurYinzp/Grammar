import CryptoKit
import Foundation

/// Privacy-preserving, persistent 4-level suppression store (modeled on Grammarly's feedback model):
/// 1. **Ignore once** — `IgnoredFixes`: the change and the words around it as salted hashes. Typing on in the sentence
///    will not resurrect the ignored suggestion, and **no plaintext user prose is persisted**.
/// 2. **Mute rule** — disables a specific `ruleID` globally ("Turn off suggestions like this").
/// 3. **Mute category in app** — disables a `FixCategory` within a specific app bundle ID (e.g. Clarity in Slack).
/// 4. **Add to dictionary** — handled by `PersonalDictionary` alongside this store.
public struct SuppressionStore: Codable, Equatable, Sendable {
    public var instanceCapacity: Int
    private var ignored = IgnoredFixes()
    /// Ignored instances stored before `IgnoredFixes` (SHA-256 of the change with 32 UTF-16 units on each side), oldest
    /// first. Still honoured, never added to.
    public private(set) var ignoredOrder: [String] = []
    /// O(1) lookup index mirroring `ignoredOrder` (derived on decode, not serialized).
    private var ignoredSet: Set<String> = []
    /// Muted `ruleID` values (e.g. `"email-tone/hope-email-finds-well"`, `"advanced:clarity"`).
    public private(set) var mutedRules: Set<String> = []
    /// Bundle ID → muted category raw values.
    public private(set) var mutedCategoriesByApp: [String: Set<String>] = [:]

    private static let windowRadius = 32

    private enum CodingKeys: String, CodingKey {
        case instanceCapacity, ignored, ignoredOrder, mutedRules, mutedCategoriesByApp
    }

    public init(instanceCapacity: Int = 1000) {
        self.instanceCapacity = max(50, instanceCapacity)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instanceCapacity = max(50, try c.decodeIfPresent(Int.self, forKey: .instanceCapacity) ?? 1000)
        ignored = try c.decodeIfPresent(IgnoredFixes.self, forKey: .ignored) ?? IgnoredFixes()
        ignoredOrder = try c.decodeIfPresent([String].self, forKey: .ignoredOrder) ?? []
        ignoredSet = Set(ignoredOrder)
        mutedRules = try c.decodeIfPresent(Set<String>.self, forKey: .mutedRules) ?? []
        mutedCategoriesByApp = try c.decodeIfPresent([String: Set<String>].self, forKey: .mutedCategoriesByApp) ?? [:]
    }

    public var isEmpty: Bool {
        ignoredCount == 0 && mutedRules.isEmpty && mutedCategoriesByApp.isEmpty
    }

    public var ignoredCount: Int { ignoredOrder.count + ignored.count }

    // MARK: - Ignore once

    public mutating func ignoreInstance(_ edit: Edit, in text: String) {
        ignored.insert(edit, in: text)
        let extra = ignoredCount - instanceCapacity
        if extra > 0 {
            let drop = min(extra, ignoredOrder.count)
            ignoredSet.subtract(ignoredOrder.prefix(drop))
            ignoredOrder.removeFirst(drop)
            ignored.keepLast(instanceCapacity)
        }
    }

    public func isInstanceIgnored(_ edit: Edit, in text: String) -> Bool {
        if ignored.contains(edit, in: text) { return true }
        guard !ignoredSet.isEmpty, let hash = Self.fingerprint(edit, in: text) else { return false }
        return ignoredSet.contains(hash)
    }

    public mutating func clearIgnoredInstances() {
        ignored.removeAll()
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

    /// Rules that were merged or renamed: muted under the old ID, the rule stays muted under the new one.
    public mutating func renameMutedRules(_ renamed: [String: String]) {
        for old in mutedRules {
            guard let new = renamed[old] else { continue }
            mutedRules.remove(old)
            mutedRules.insert(new)
        }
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

    // MARK: - Fingerprint of the older entries (no plaintext stored)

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
