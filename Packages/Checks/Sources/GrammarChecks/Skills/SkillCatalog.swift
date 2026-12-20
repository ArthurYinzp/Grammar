import Foundation

/// One file that could not be loaded. The app shows these in Settings › Skills without taking other skills down.
public struct SkillProblem: Equatable, Sendable, Identifiable {
    public let file: URL?
    public let message: String

    public init(file: URL?, message: String) {
        self.file = file
        self.message = message
    }

    public var id: String { (file?.path ?? "input") + "\n" + message }
}

public struct SkillCatalog: Equatable, Sendable {
    public var skills: [SkillDefinition]
    public var problems: [SkillProblem]

    public init(skills: [SkillDefinition] = [], problems: [SkillProblem] = []) {
        self.skills = skills
        self.problems = problems
    }

    /// Loads every `*.skill.json` directly inside `directory`. README files, dotfiles and names beginning with
    /// `_` (notably `_template.skill.json`) are ignored. One bad file produces one visible problem and never
    /// prevents the other skills from loading.
    public static func load(from directory: URL) -> SkillCatalog {
        let fm = FileManager.default
        let files: [URL]
        do {
            files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                                               options: [.skipsHiddenFiles])
                .filter { url in
                    let name = url.lastPathComponent
                    return name.hasSuffix(".json") && !name.hasPrefix("_")
                        && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        } catch {
            return SkillCatalog(problems: [SkillProblem(file: directory,
                                                        message: "Could not read the Skills folder: \(error.localizedDescription)")])
        }

        var catalog = SkillCatalog()
        var owners: [String: URL] = [:]
        for file in files {
            do {
                let data = try Data(contentsOf: file)
                let definition = try parse(data, file: file)
                if let owner = owners[definition.document.id] {
                    catalog.problems.append(SkillProblem(
                        file: file,
                        message: "Skill id “\(definition.document.id)” is already used by \(owner.lastPathComponent)."))
                    continue
                }
                owners[definition.document.id] = file
                catalog.skills.append(definition)
            } catch {
                catalog.problems.append(SkillProblem(file: file, message: readable(error)))
            }
        }
        return catalog
    }

    public static func parse(_ data: Data, file: URL? = nil) throws -> SkillDefinition {
        do {
            let document = try JSONDecoder().decode(SkillDocument.self, from: data)
            return try SkillDefinition(document: document, sourceURL: file)
        } catch let error as DecodingError {
            throw SkillValidationError(readable(error))
        }
    }

    private static func readable(_ error: Error) -> String {
        if let e = error as? DecodingError {
            switch e {
            case .keyNotFound(let key, _): return "Missing field “\(key.stringValue)”."
            case .typeMismatch(_, let c): return "Wrong value type for “\(path(c)).”"
            case .valueNotFound(_, let c): return "Missing value for “\(path(c)).”"
            case .dataCorrupted(let c):
                return c.debugDescription.isEmpty ? "The file is not valid JSON." : c.debugDescription
            @unknown default: return "The file is not valid JSON."
            }
        }
        return error.localizedDescription
    }

    private static func path(_ context: DecodingError.Context) -> String {
        let parts = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }
        return parts.isEmpty ? "root" : parts.joined(separator: ".")
    }
}

/// Built-in skill files shipped inside the app/package resources.
public enum BundledSkills {
    public static var directory: URL? {
        let fm = FileManager.default
        func firstDirectory(_ candidates: [URL?]) -> URL? {
            candidates.compactMap { $0 }.first { url in
                var dir: ObjCBool = false
                return fm.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
            }
        }
        var mainCandidates: [URL?] = []
        if let resources = Bundle.main.resourceURL {
            mainCandidates.append(resources.appendingPathComponent("Skills"))
            mainCandidates.append(resources.appendingPathComponent("Grammar_GrammarChecks.bundle")
                .appendingPathComponent("Skills"))
            mainCandidates.append(resources.appendingPathComponent("Grammar_GrammarChecks.bundle")
                .appendingPathComponent("Resources").appendingPathComponent("Skills"))
            mainCandidates.append(resources.appendingPathComponent("Grammar_GrammarChecks.bundle")
                .appendingPathComponent("Contents").appendingPathComponent("Resources")
                .appendingPathComponent("Skills"))
        }
        if let found = firstDirectory(mainCandidates) { return found }
        // In unit tests and a plain `swift build`, SwiftPM's resource bundle is the source.
        return Bundle.module.resourceURL?.appendingPathComponent("Skills")
    }

    public static func files() -> [URL] {
        guard let directory else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    public static func load() -> SkillCatalog {
        guard let directory else {
            return SkillCatalog(problems: [SkillProblem(file: nil, message: "The bundled Skills folder is missing.")])
        }
        return SkillCatalog.load(from: directory)
    }
}
