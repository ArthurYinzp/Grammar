// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Grammar",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Grammar", targets: ["Grammar"]),
        .library(name: "GrammarCore", targets: ["GrammarCore"]),
        .library(name: "GrammarChecks", targets: ["GrammarChecks"]),
        .library(name: "GrammarServices", targets: ["GrammarServices"]),
    ],
    dependencies: [
        // Updates of official builds (MIT). App target only; the core package stays free of it.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        // Pure Swift: prompt, LLM client, post-filters, diff. No AppKit, unit-tested.
        .target(name: "GrammarCore", path: "Packages/Core/Sources/GrammarCore"),
        .testTarget(
            name: "GrammarCoreTests",
            dependencies: ["GrammarCore"],
            path: "Packages/Core/Tests/GrammarCoreTests"
        ),
        // Writing checks on one kernel (`Check`, `CheckRegistry`, `CheckRunner`): the pipeline and dual review wrapped,
        // offline rules, LLM span and document checks. Pure Swift, no AppKit.
        .target(
            name: "GrammarChecks",
            dependencies: ["GrammarCore"],
            path: "Packages/Checks/Sources/GrammarChecks",
            resources: [.copy("Resources/Skills"), .copy("Resources/WordLists"), .copy("Resources/AIStyle")]
        ),
        .testTarget(
            name: "GrammarChecksTests",
            dependencies: ["GrammarChecks"],
            path: "Packages/Checks/Tests/GrammarChecksTests"
        ),
        // Bring-your-own-key and free web services, on demand only: scholarly citation search, similarity and AI
        // detection providers. No AppKit; keys come from the app.
        .target(name: "GrammarServices", dependencies: ["GrammarCore", "GrammarChecks"],
                path: "Packages/Services/Sources/GrammarServices"),
        .testTarget(
            name: "GrammarServicesTests",
            dependencies: ["GrammarServices"],
            path: "Packages/Services/Tests/GrammarServicesTests"
        ),
        // eval/: runs the checks' offline rules and recorded LLM replies through GrammarChecks (`eval/checks_report.py`).
        .executableTarget(
            name: "grammar-eval-checks",
            dependencies: ["GrammarChecks"],
            path: "eval/checks/runner"
        ),
        // eval/: scores the settings' post-filters on recorded model replies with the real Core code
        // (`eval/settings_report.py` runs it). Not part of the app.
        .executableTarget(
            name: "grammar-eval-filter",
            dependencies: ["GrammarCore"],
            path: "eval/filter"
        ),
        // eval/: runs benchmark cases through Apple's built-in model or llama-server and times them, on any Mac
        // without Xcode (`Scripts/make-bench-kit.sh`, `eval/bench_remote.py`). Not part of the app.
        .executableTarget(
            name: "grammar-eval-run",
            dependencies: ["GrammarCore"],
            path: "eval/runner"
        ),
        // Menu-bar app: accessibility, hotkey, correction panels, Apple Intelligence and DeepSeek.
        .executableTarget(
            name: "Grammar",
            dependencies: ["GrammarCore", "GrammarChecks", "GrammarServices", .product(name: "Sparkle", package: "Sparkle")],
            path: "App/Sources/Grammar"
        ),
        // The app's review on a field in memory: no Accessibility permission, no model.
        .testTarget(name: "GrammarTests", dependencies: ["Grammar"], path: "App/Tests/GrammarTests"),
    ],
    swiftLanguageModes: [.v5]
)
