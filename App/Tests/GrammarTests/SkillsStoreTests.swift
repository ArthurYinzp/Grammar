import Foundation
import GrammarChecks
import GrammarCore
import Testing
@testable import Grammar

@MainActor
@Suite(.serialized)
struct SkillsStoreTests {
    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("grammar-skills-test-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func seedsBuiltinsAndKeepsUserEdits() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SkillsStore(directory: folder)
        #expect(store.skills.map(\.id) == [
            "academic-style", "business-clarity", "common-spelling", "conciseness-plus", "email-clarity", "email-tone",
            "grammar-essentials", "inclusive-language", "learner-english", "plain-language", "punctuation-spacing",
            "repetition-redundancy",
        ])
        #expect(store.problems.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("_template.skill.json").path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("README.md").path))

        let inclusive = folder.appendingPathComponent("inclusive-language.skill.json")
        var json = try String(contentsOf: inclusive, encoding: .utf8)
        json = json.replacingOccurrences(of: "\"name\": \"Inclusive language\"",
                                         with: "\"name\": \"My inclusive rules\"")
        try json.write(to: inclusive, atomically: true, encoding: .utf8)
        store.reload()
        #expect(store.skills.first { $0.id == "inclusive-language" }?.definition.document.name == "My inclusive rules")
        #expect(store.skills.first { $0.id == "inclusive-language" }?.isModified == true)

        // A relaunch seeds missing bundled files only; the edited built-in stays as the user left it.
        let relaunched = SkillsStore(directory: folder)
        #expect(relaunched.skills.first { $0.id == "inclusive-language" }?.definition.document.name
            == "My inclusive rules")
    }

    @Test func unmodifiedBuiltinUpdatesAndEditedBuiltinSurvives() throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let v1 = root.appendingPathComponent("v1")
        let v2 = root.appendingPathComponent("v2")
        let live = root.appendingPathComponent("live")
        try FileManager.default.createDirectory(at: v1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: v2, withIntermediateDirectories: true)
        let one = v1.appendingPathComponent("sample.json")
        let two = v2.appendingPathComponent("sample.json")
        let make = { (name: String) in
            """
            {"schemaVersion":1,"id":"sample","name":"\(name)","category":"style","rules":[
              {"id":"r","type":"phrase","find":"a","replace":"b","reason":"R."}
            ]}
            """
        }
        try Data(make("Bundled v1").utf8).write(to: one)
        try Data(make("Bundled v2").utf8).write(to: two)

        let first = SkillsStore(directory: live, bundledFiles: [one])
        #expect(first.skills.first?.definition.document.name == "Bundled v1")
        let updated = SkillsStore(directory: live, bundledFiles: [two])
        #expect(updated.skills.first?.definition.document.name == "Bundled v2")
        #expect(updated.skills.first?.isModified == false)

        let local = live.appendingPathComponent("sample.json")
        var json = try String(contentsOf: local, encoding: .utf8)
        json = json.replacingOccurrences(of: "Bundled v2", with: "My edited rule")
        try json.write(to: local, atomically: true, encoding: .utf8)
        updated.reload()
        #expect(updated.skills.first?.isModified == true)

        let afterRelaunch = SkillsStore(directory: live, bundledFiles: [two])
        #expect(afterRelaunch.skills.first?.definition.document.name == "My edited rule")
        afterRelaunch.restoreBundled()
        #expect(afterRelaunch.skills.first?.definition.document.name == "Bundled v2")
        #expect(afterRelaunch.skills.first?.isModified == false)
    }

    /// A rule turned off before it was merged stays off; one that a file edited by the user still has keeps its ID.
    @Test func aMergedRuleStaysMuted() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SkillsStore(directory: folder)
        var muted = SuppressionStore()
        for id in ["grammar-essentials/we-was", "grammar-essentials/alot", "email-tone/hope", "common-spelling/recieve"] {
            muted.muteRule(id)
        }
        muted.renameMutedRules(store.renamedRules)
        #expect(muted.mutedRules == ["grammar-essentials/plural-subject", "common-spelling/alot", "email-tone/hope",
                                     "common-spelling/recieve"])

        try Data("""
        {"schemaVersion":1,"id":"grammar-essentials","name":"Mine","category":"grammar","rules":[
          {"id":"alot","type":"phrase","find":"alot","replace":"a lot","reason":"R."}
        ]}
        """.utf8).write(to: folder.appendingPathComponent("grammar-essentials.skill.json"))
        store.reload()
        #expect(store.renamedRules["grammar-essentials/alot"] == nil)
        #expect(store.renamedRules["grammar-essentials/we-was"] == nil)
    }

    @Test func oneBadFileDoesNotBlockValidSkills() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: folder.appendingPathComponent("broken.json"))
        let store = SkillsStore(directory: folder)
        #expect(store.skills.count == 12)
        #expect(store.problems.count == 1)
        #expect(store.problems[0].file?.lastPathComponent == "broken.json")
    }

    @Test func inPlaceEditIsPickedUpWithoutPressingReload() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SkillsStore(directory: folder)
        let file = folder.appendingPathComponent("plain-language.skill.json")
        var json = try String(contentsOf: file, encoding: .utf8)
        json = json.replacingOccurrences(of: "\"name\": \"Plain language\"",
                                         with: "\"name\": \"Plain wording\"")
        // A plain overwrite (not an atomic rename) is what several editors and shell scripts do.
        try json.write(to: file, atomically: false, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(1_300))
        #expect(store.skills.first { $0.id == "plain-language" }?.definition.document.name == "Plain wording")
    }

    @Test func explicitSkillSwitchSurvivesRelaunch() {
        let suite = "GrammarSkillSettingsTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = AppSettings(defaults: defaults)
        #expect(first.isSkillOn("plain-language", default: true))
        first.setSkill("plain-language", on: false)
        let second = AppSettings(defaults: defaults)
        #expect(!second.isSkillOn("plain-language", default: true))
    }

    @Test func checksControllerIncludesOnlyEnabledSkills() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json = """
        {"schemaVersion":1,"id":"team-style","name":"Team style","category":"style","enabled":true,"rules":[
          {"id":"direct","type":"phrase","find":"very good","replace":"excellent","reason":"More direct."}
        ]}
        """
        try Data(json.utf8).write(to: folder.appendingPathComponent("team-style.json"))
        let store = SkillsStore(directory: folder, seedBuiltins: false)
        let defaults = UserDefaults(suiteName: "GrammarSkillCheckFlowTests")!
        defaults.removePersistentDomain(forName: "GrammarSkillCheckFlowTests")
        defer { defaults.removePersistentDomain(forName: "GrammarSkillCheckFlowTests") }
        let settings = AppSettings(defaults: defaults)
        settings.improve = true
        let checks = ChecksController(settings: settings, models: ModelController(settings: settings),
                                      messages: MessagePresenter(settings: settings), targetBundle: { nil }, skills: store)
        let id = CheckID(rawValue: "skill.team-style")
        #expect(checks.enabledChecks(onDemand: true).contains { $0.descriptor.id == id })
        settings.setSkill("team-style", on: false)
        #expect(!checks.enabledChecks(onDemand: true).contains { $0.descriptor.id == id })
    }

    @Test func watchesOnlyActiveJsonFilesAndSurvivesAtomicRename() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SkillsStore(directory: folder)
        #expect(!store.watchedFileNames.contains("README.md"))
        #expect(!store.watchedFileNames.contains("_template.skill.json"))
        #expect(store.watchedFileNames.contains("plain-language.skill.json"))

        let file = folder.appendingPathComponent("plain-language.skill.json")
        // First an atomic write (replaces inode), then an in-place overwrite (needs refreshed file watcher).
        let original = try String(contentsOf: file, encoding: .utf8)
        let atomic = original.replacingOccurrences(of: "\"name\": \"Plain language\"",
                                                   with: "\"name\": \"Atomic edit\"")
        try atomic.write(to: file, atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(500))
        #expect(store.skills.first { $0.id == "plain-language" }?.definition.document.name == "Atomic edit")

        let inPlace = atomic.replacingOccurrences(of: "\"name\": \"Atomic edit\"",
                                                  with: "\"name\": \"In-place after atomic\"")
        try inPlace.write(to: file, atomically: false, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(800))
        #expect(store.skills.first { $0.id == "plain-language" }?.definition.document.name == "In-place after atomic")
    }

    @Test func legacyMigrationCopiesWithoutDeletingUpstreamData() throws {
        let root = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("Application Support")
        let logs = root.appendingPathComponent("Logs")
        let mebokiSupport = support.appendingPathComponent("Meboki")
        let mebokiLogs = logs.appendingPathComponent("Meboki")
        try FileManager.default.createDirectory(at: mebokiSupport, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mebokiLogs, withIntermediateDirectories: true)
        try Data("practice".utf8).write(to: mebokiSupport.appendingPathComponent("Meboki Practice.txt"))
        try Data("log".utf8).write(to: mebokiLogs.appendingPathComponent("meboki.log"))

        LegacyMigration.migrateFiles(supportRoot: support, logsRoot: logs)

        // Upstream Meboki files stay untouched.
        #expect(FileManager.default.fileExists(atPath: mebokiSupport.appendingPathComponent("Meboki Practice.txt").path))
        #expect(FileManager.default.fileExists(atPath: mebokiLogs.appendingPathComponent("meboki.log").path))
        // Grammar receives renamed copies.
        #expect(FileManager.default.fileExists(atPath: support.appendingPathComponent("Grammar/Grammar Practice.txt").path))
        #expect(FileManager.default.fileExists(atPath: logs.appendingPathComponent("Grammar/grammar.log").path))
    }
}
