import Foundation

/// One-time copy of data left by older builds. Runs before anything reads them (`main.swift`), only in the
/// bundled app, so a debug binary never touches real data. Never overwrites existing Grammar data and never
/// moves or deletes another app's files (`Meboki` stays intact if installed side by side).
///
/// - Bundle IDs `com.meboki.app`, `dev.local.meboki` and `dev.local.proofreader`: settings, support files,
///   practice note and logs are copied into Grammar's own locations.
///
/// API keys are copied once on demand by `APIKeyStore` (reading an old Keychain item may prompt once).
enum LegacyMigration {
    static let bundleID = "com.arthuryin.grammar"
    static let legacyBundleIDs = ["com.meboki.app", "dev.local.meboki", "dev.local.proofreader"]
    private static let doneKey = "migratedFromDevLocal"

    static func run() {
        guard Bundle.main.bundleIdentifier == bundleID else { return }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }

        // Newest first: a key set by both old builds takes the newest value.
        for legacy in legacyBundleIDs {
            guard let old = defaults.persistentDomain(forName: legacy), !old.isEmpty else { continue }
            for (key, value) in old where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }

        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let logs = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs")
        migrateFiles(supportRoot: support, logsRoot: logs)

        defaults.set(true, forKey: doneKey)
    }

    /// Copies legacy Application Support and Logs directories non-destructively into Grammar's own folders.
    static func migrateFiles(supportRoot support: URL, logsRoot logs: URL) {
        let grammarSupport = support.appendingPathComponent("Grammar")
        let grammarLogs = logs.appendingPathComponent("Grammar")

        // Newest first so existing Grammar data wins, then Meboki, then Proofreader.
        copyIfMissing(support.appendingPathComponent("Meboki"), to: grammarSupport)
        copyIfMissing(support.appendingPathComponent("Proofreader"), to: grammarSupport)
        renameInsideOwned(grammarSupport.appendingPathComponent("Meboki Practice.txt"),
                          to: grammarSupport.appendingPathComponent("Grammar Practice.txt"))
        renameInsideOwned(grammarSupport.appendingPathComponent("Proofreader Practice.txt"),
                          to: grammarSupport.appendingPathComponent("Grammar Practice.txt"))

        copyIfMissing(logs.appendingPathComponent("Meboki"), to: grammarLogs)
        copyIfMissing(logs.appendingPathComponent("Proofreader"), to: grammarLogs)
        renameInsideOwned(grammarLogs.appendingPathComponent("meboki.log"),
                          to: grammarLogs.appendingPathComponent("grammar.log"))
        renameInsideOwned(grammarLogs.appendingPathComponent("proofreader.log"),
                          to: grammarLogs.appendingPathComponent("grammar.log"))
    }

    private static func copyIfMissing(_ from: URL, to: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { return }
        try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.copyItem(at: from, to: to)
    }

    private static func renameInsideOwned(_ from: URL, to: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { return }
        try? fm.moveItem(at: from, to: to)
    }
}
