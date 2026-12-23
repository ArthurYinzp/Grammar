import Foundation

/// A folder of `GrammarChecks/Resources`: in the app's own Resources (`make-app.sh` copies it there), else in SwiftPM's bundle.
enum BundledResources {
    static func directory(_ name: String) -> URL? {
        func isDirectory(_ url: URL) -> Bool {
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
        }
        if let resources = Bundle.main.resourceURL {
            let bundle = "Grammar_GrammarChecks.bundle"
            let places = [name, "\(bundle)/\(name)", "\(bundle)/Resources/\(name)", "\(bundle)/Contents/Resources/\(name)"]
            if let found = places.map({ resources.appendingPathComponent($0) }).first(where: isDirectory) { return found }
        }
        // In unit tests and a plain `swift build`, SwiftPM's resource bundle is the source.
        return Bundle.module.resourceURL?.appendingPathComponent(name)
    }
}
