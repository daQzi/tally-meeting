// swift-tools-version: 6.0
import PackageDescription

// The public app reuses only local sources from the pinned shared packages.
let package = Package(
    name: "MeetingLocalShared",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TallySharedCore", targets: ["TallySharedCore"]),
        .library(name: "TallySharedUI", targets: ["TallySharedUI"])
    ],
    targets: [
        .target(name: "TallySharedCore", path: "packages/tally-shared-apple/Sources/TallySharedCore",
                exclude: ["Cloud", "Licensing"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "TallySharedUI", dependencies: ["TallySharedCore"],
                path: "packages/tally-shared-apple/Sources/TallySharedUI", exclude: ["CloudLoginGateView.swift"])
    ]
)
