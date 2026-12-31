// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LedgerUI",
    platforms: [.iOS("26.0")],
    products: [.library(name: "LedgerUI", targets: ["LedgerUI"])],
    dependencies: [.package(path: "../LedgerCore")],
    targets: [
        .target(
            name: "LedgerUI", dependencies: ["LedgerCore"],
            resources: [
                .copy("Resources/deepseek-logo.png"), .copy("Resources/Lucide.json"),
                .copy("Resources/Lucide-LICENSE.txt"),
                .copy("Resources/LedgerTypes"),
                .copy("Resources/CategoryIcons.json"),
            ]),
        .testTarget(
            name: "LedgerUITests", dependencies: ["LedgerUI", "LedgerCore"], resources: [.process("Resources")]),
    ]
)
