// swift-tools-version: 6.0

import PackageDescription
import Foundation

let env = ProcessInfo.processInfo.environment
let flavor = env["TALLY_BUILD_FLAVOR"] ?? "opensource"
guard ["official", "dev", "opensource"].contains(flavor) else { fatalError("Invalid TALLY_BUILD_FLAVOR") }
let cloudEnabled = flavor != "opensource"
if cloudEnabled {
    var origin = env["TALLY_CLOUD_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if flavor == "dev", origin.isEmpty, env["TALLY_IGNORE_LOCAL_ENDPOINTS"] != "1" {
        let local = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../shared/network/default_endpoints.local.json")
        if let data = try? Data(contentsOf: local),
           let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            origin = (config["cloud_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }
    guard let url = URLComponents(string: origin), url.scheme == "https",
          url.host?.isEmpty == false, url.user == nil, url.password == nil, url.port != 0,
          url.query == nil, url.fragment == nil, url.path.isEmpty || url.path == "/" else {
        fatalError("Official and Dev builds require an explicit HTTPS cloud origin")
    }
}
// TALLY_OFFICIAL gates the shared Cloud implementation; TALLY_DEV overrides its local identity.
var edition: [SwiftSetting] = [.define(cloudEnabled ? "TALLY_OFFICIAL" : "TALLY_OPENSOURCE"), .swiftLanguageMode(.v6)]
if flavor == "dev" { edition.append(.define("TALLY_DEV")) }

// Keep the CLI, Dev and Open Source independent of the official updater.
let official = flavor == "official"
let updaterTargets: [Target] = official ? [
    .binaryTarget(
        name: "Sparkle",
        url: "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-for-Swift-Package-Manager.zip",
        checksum: "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"
    )
] : []

let package = Package(
    name: "TallyMeeting",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "TallyMeetingCore",
            targets: ["TallyMeetingCore"]
        ),
        .executable(
            name: "TallyMeeting",
            targets: ["TallyMeeting"]
        ),
        .executable(
            name: "tally-meeting-cli",
            targets: ["TallyMeetingCLI"]
        )
    ],
    dependencies: [
        .package(name: "tally-shared-apple", path: cloudEnabled ? "../../packages/tally-shared-apple" : "../..")
    ],
    targets: updaterTargets + [
        .target(
            name: "TallyMeetingCore",
            dependencies: [
                .product(name: "TallySharedCore", package: "tally-shared-apple")
            ],
            path: "Sources/TallyMeetingCore",
            swiftSettings: edition,
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Accelerate"),
                .linkedFramework("OSLog"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "TallyMeeting",
            dependencies: [
                .product(name: "TallySharedCore", package: "tally-shared-apple"),
                .product(name: "TallySharedUI", package: "tally-shared-apple"),
                "TallyMeetingCore"
            ] + (official ? ["Sparkle"] : []),
            path: "Sources/TallyMeeting",
            exclude: cloudEnabled ? [] : ["AI/MeetingCloudTransport.swift", "Listen/TallyRealtimeSTTClient.swift", "UI/CreditUsageList.swift"],
            swiftSettings: edition,
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Speech"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Vision"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("PDFKit"),
                .linkedFramework("EventKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Security"),
                .linkedFramework("OSLog"),
                .linkedFramework("UserNotifications")
            ] + (official ? [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])] : [])
        ),
        .executableTarget(
            name: "TallyMeetingCLI",
            dependencies: [
                "TallyMeetingCore"
            ],
            path: "Sources/TallyMeetingCLI",
            swiftSettings: edition,
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "TallyMeetingCoreTests",
            dependencies: [
                "TallyMeetingCore",
                .product(name: "TallySharedCore", package: "tally-shared-apple")
            ],
            path: "Tests/TallyMeetingCoreTests",
            swiftSettings: edition
        )
    ]
)
