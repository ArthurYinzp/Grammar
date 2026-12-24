import AppKit
import GrammarCore

/// Pure presentation builders turning a `ReviewSession`'s current fix into `CardState` or `IslandReview`.
/// Separated from `ReviewController` so session lifecycle and popup formatting evolve independently.
@MainActor
enum ReviewCardBuilder {
    static func cardState(for session: ReviewSession, at index: Int,
                          position: (n: Int, total: Int), swap: FixSwap,
                          settings: AppSettings, updateBadge: UpdateNudge.Badge?) -> CardState {
        let fix = session.list.fixes[index]
        let dots: [ProgressDots.Dot] = session.list.fixes.indices.map { j in
            if j == index { return .current }
            switch session.list.fixes[j].status {
            case .pending: return .pending
            case .applied: return .applied
            case .skipped: return .skipped
            }
        }
        let app = session.snapshot.app
        let muteAppName = app?.bundleIdentifier != nil ? (app?.localizedName ?? app?.bundleIdentifier) : nil
        let rawOriginal = fix.edit.original.trimmingCharacters(in: .whitespacesAndNewlines)
        let dictionaryWord: String? = (!rawOriginal.isEmpty
            && rawOriginal.count <= 40
            && !rawOriginal.contains(where: \.isWhitespace)
            && rawOriginal.rangeOfCharacter(from: .letters) != nil) ? rawOriginal : nil
        return CardState(category: fix.category, swap: swap, reason: fix.reason, dots: dots,
                         position: position.n, pending: position.total,
                         applyAll: session.list.applyAllCount,
                         footer: footerLine(for: fix, in: session, settings: settings),
                         update: updateBadge,
                         canMuteRule: !(fix.ruleID ?? "").isEmpty,
                         muteAppName: muteAppName,
                         dictionaryWord: dictionaryWord)
    }

    static func islandReview(for session: ReviewSession, at index: Int,
                             position: (n: Int, total: Int), swap: FixSwap,
                             explainFixes: Bool, updateBadge: UpdateNudge.Badge?) -> IslandReview {
        let fix = session.list.fixes[index]
        let upcoming: [IslandFix] = session.list.pendingIndices.filter { $0 != index }.prefix(3).compactMap { j in
            session.list.swap(at: j).map { IslandFix(category: session.list.fixes[j].category, swap: $0) }
        }
        let reason = explainFixes ? "\(fix.category.title) · \(fix.reason)" : fix.category.title
        return IslandReview(fix: IslandFix(category: fix.category, swap: swap), reason: reason,
                            upcoming: upcoming, position: position.n, pending: position.total,
                            applyAll: session.list.applyAllCount, update: updateBadge)
    }

    private static func footerLine(for fix: Fix, in s: ReviewSession, settings: AppSettings) -> String {
        var footer: String
        if fix.source == .checks, !fix.isRemote {
            footer = String(localized: "Rules")
        } else if fix.source == .advanced || fix.source == .checks {
            footer = "\(s.reviewProvider ?? CloudProvider.deepSeek.name) · \(s.reviewModel ?? settings.dualModel.name)"
        } else if let provider = s.cloudProvider?.name, !s.modelName.hasPrefix(provider + " "), !s.modelName.hasPrefix(provider + " (") {
            footer = "\(provider) · \(s.modelName)"
        } else {
            footer = s.modelName
        }
        if let rate = s.aiRate { footer += " · " + String(localized: "AI rate about \(rate.score)%") }
        return footer
    }
}
