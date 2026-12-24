import AppKit
import Combine
import CryptoKit
import GrammarChecks
import GrammarCore

/// Editable detection rules installed in Application Support/Grammar/Skills. The store seeds the files shipped with
/// the app, loads every valid `*.skill.json`, watches for edits, and gives Settings and the check flow one live view
/// of the folder. The execution code never contains a skill's rule list.
@MainActor
final class SkillsStore: ObservableObject {
    struct Installed: Identifiable, Equatable {
        let definition: SkillDefinition
        let url: URL
        let isBuiltin: Bool
        let isModified: Bool

        var id: String { definition.document.id }
        /// Every word of a plain word list counts, as each can be turned off alone.
        var ruleCount: Int { definition.ruleIDs.count }
    }

    let directory: URL
    @Published private(set) var skills: [Installed] = []
    @Published private(set) var problems: [SkillProblem] = []

    private struct BundledState: Codable {
        var version = 1
        var files: [String: String]
    }

    private let bundledSources: [URL]
    private let bundledHashes: [String: String]
    private var setupProblems: [SkillProblem] = []
    private var watcher: DispatchSourceFileSystemObject?
    private var fileWatchers: [String: (source: DispatchSourceFileSystemObject, inode: UInt64)] = [:]
    private var reloadWork: DispatchWorkItem?
    var watchedFileNames: Set<String> { Set(fileWatchers.keys) }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Grammar", isDirectory: true)
            .appendingPathComponent("Skills", isDirectory: true)
    }

    init(directory: URL? = nil, seedBuiltins: Bool = true, bundledFiles: [URL]? = nil) {
        self.directory = directory ?? Self.defaultDirectory
        let sources = seedBuiltins ? (bundledFiles ?? BundledSkills.files()) : []
        bundledSources = sources
        bundledHashes = Dictionary(uniqueKeysWithValues: sources.compactMap { url in
            Self.hash(url).map { (url.lastPathComponent, $0) }
        })
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        if seedBuiltins { syncBundled() }
        reload()
        startWatching()
    }

    deinit {
        reloadWork?.cancel()
        watcher?.cancel()
        for entry in fileWatchers.values { entry.source.cancel() }
    }

    /// Every valid skill, including disabled ones. The check flow applies the user's switches separately.
    var checks: [SkillCheck] { skills.map { $0.definition.check } }

    func enabledChecks(for settings: AppSettings) -> [SkillCheck] {
        skills.compactMap { item in
            let d = item.definition.document
            return settings.isSkillOn(d.id, default: d.enabled) ? item.definition.check : nil
        }
    }

    /// Rules that took over an earlier one, by its ID. An ID a loaded rule still has (a file the user edited) stays.
    var renamedRules: [String: String] {
        let current = skills.reduce(into: Set<String>()) { $0.formUnion($1.definition.ruleIDs) }
        return skills.reduce(into: [:]) { all, item in
            for (old, new) in item.definition.formerRuleIDs where !current.contains(old) { all[old] = new }
        }
    }

    /// One composition point for every check registry: install the active Skills and return their IDs for the
    /// registry's gate. Disabled and invalid Skills never enter a run.
    @discardableResult
    func register(into registry: inout CheckRegistry, enabled: inout Set<CheckID>,
                  settings: AppSettings) -> Set<CheckID> {
        let active = enabledChecks(for: settings)
        for check in active {
            registry.register(check)
            enabled.insert(check.descriptor.id)
        }
        return Set(active.map { $0.descriptor.id })
    }

    /// Reloads on demand (Settings › Skills › Reload) and after directory events.
    func reload() {
        let catalog = SkillCatalog.load(from: directory)
        skills = catalog.skills.map {
            let url = $0.sourceURL ?? directory
            let builtin = bundledHashes[url.lastPathComponent] != nil
            return Installed(definition: $0, url: url, isBuiltin: builtin,
                             isModified: builtin && Self.hash(url) != bundledHashes[url.lastPathComponent])
        }
        problems = setupProblems + catalog.problems
        watchFiles()
    }

    // MARK: Folder actions

    func openFolder() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    func open(_ item: Installed) {
        NSWorkspace.shared.open(item.url)
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openTemplate() {
        let template = directory.appendingPathComponent("_template.skill.json")
        if FileManager.default.fileExists(atPath: template.path) { NSWorkspace.shared.open(template) }
    }

    /// Makes an editable, uniquely named copy of the documented template and opens it in the default JSON editor.
    /// The copied skill starts disabled so the user can test it before it joins live checks.
    @discardableResult
    func createFromTemplate() -> URL? {
        let fm = FileManager.default
        let source = directory.appendingPathComponent("_template.skill.json")
        guard fm.fileExists(atPath: source.path) else { return nil }
        let name = uniqueName(startingWith: "my-skill")
        let destination = directory.appendingPathComponent(name + ".skill.json")
        do {
            let data = try Data(contentsOf: source)
            var document = try JSONDecoder().decode(SkillDocument.self, from: data)
            document.id = name
            document.name = "My Skill"
            document.enabled = false
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(document).write(to: destination, options: .atomic)
            reload()
            NSWorkspace.shared.open(destination)
            return destination
        } catch {
            problems.append(SkillProblem(file: destination,
                                         message: "Could not create a skill from the template: \(error.localizedDescription)"))
            return nil
        }
    }

    /// Replaces bundled files with the copies shipped in this app. User-created skill files are untouched.
    func restoreBundled() {
        setupProblems = []
        syncBundled(overwrite: true)
        reload()
    }

    // MARK: Seeding and watching

    /// Keeps the live folder in step with the files shipped by the app:
    /// - missing bundled files are copied;
    /// - an unmodified built-in is updated when a new app build ships a newer version;
    /// - a file edited by the user/AI is never overwritten by an automatic sync.
    private func syncBundled(overwrite: Bool = false) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let previous = loadBundledState()?.files ?? [:]
        for source in bundledSources {
            let destination = directory.appendingPathComponent(source.lastPathComponent)
            let incoming = Self.hash(source)
            let existing = Self.hash(destination)
            let wasUnmodified = existing != nil && previous[source.lastPathComponent] == existing
            guard overwrite || existing == nil || (wasUnmodified && existing != incoming) else { continue }
            do {
                if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                try fm.copyItem(at: source, to: destination)
            } catch {
                setupProblems.append(SkillProblem(
                    file: destination,
                    message: "Could not install \(source.lastPathComponent): \(error.localizedDescription)"))
            }
        }
        saveBundledState(BundledState(files: bundledHashes))
    }

    private var bundledStateURL: URL {
        directory.appendingPathComponent(".bundled-state.json", isDirectory: false)
    }

    private func loadBundledState() -> BundledState? {
        guard let data = try? Data(contentsOf: bundledStateURL) else { return nil }
        return try? JSONDecoder().decode(BundledState.self, from: data)
    }

    private func saveBundledState(_ state: BundledState) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(state).write(to: bundledStateURL, options: .atomic)
    }

    private static func hash(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func uniqueName(startingWith base: String) -> String {
        var name = base
        var n = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(name + ".skill.json").path)
            || FileManager.default.fileExists(atPath: directory.appendingPathComponent(name + ".json").path) {
            name = "\(base)-\(n)"
            n += 1
        }
        return name
    }

    private func startWatching() {
        let fd = Darwin.open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    private func scheduleReload() {
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
        reloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// A directory descriptor misses in-place edits to an existing file. Watch each JSON file as well so external
    /// editors are noticed without a permanently polling timer. Tracks inodes so atomic rename-over saves refresh
    /// their file descriptor instead of staying bound to the deleted inode.
    private func watchFiles() {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles])) ?? [])
            .filter {
                let n = $0.lastPathComponent
                return n.hasSuffix(".json") && !n.hasPrefix("_")
                    && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }
        let names = Set(files.map(\.lastPathComponent))
        for name in Array(fileWatchers.keys) where !names.contains(name) {
            fileWatchers.removeValue(forKey: name)?.source.cancel()
        }
        for file in files {
            let name = file.lastPathComponent
            let inode = Self.inode(of: file)
            if let existing = fileWatchers[name] {
                if existing.inode == inode, inode != 0 { continue }
                fileWatchers.removeValue(forKey: name)?.source.cancel()
            }
            let fd = Darwin.open(file.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .extend, .delete, .rename, .attrib],
                queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.scheduleReload() }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            fileWatchers[name] = (source: source, inode: inode)
        }
    }

    private static func inode(of url: URL) -> UInt64 {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return 0 }
        return UInt64(st.st_ino)
    }
}
