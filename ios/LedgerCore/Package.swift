// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LedgerCore",
    platforms: [.iOS("26.0")],
    products: [.library(name: "LedgerCore", targets: ["LedgerCore"])],
    targets: [
        .target(
            name: "LedgerCore",
            resources: [
                .copy("Resources/LegacyReader.js"),
                .copy("Resources/AssistantTools.json"),
                .copy("Resources/AssistantPrompt.txt"),
                .copy("Resources/Schema.sql"),
                .copy("Resources/UpdateLogs.json"),
            ],
            linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "LedgerCoreTests", dependencies: ["LedgerCore"]),
    ]
)
