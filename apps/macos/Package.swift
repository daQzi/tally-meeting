// swift-tools-version: 6.0

import PackageDescription
import Foundation

let env = ProcessInfo.processInfo.environment
let flavor = env["TALLY_BUILD_FLAVOR"] ?? "opensource"
guard ["official", "opensource"].contains(flavor) else { fatalError("Invalid TALLY_BUILD_FLAVOR") }
let official = flavor == "official"
if official {
    guard let url = URLComponents(string: env["TALLY_CLOUD_URL"] ?? ""), url.scheme == "https",
          url.host?.isEmpty == false, url.user == nil, url.password == nil, url.port != 0,
          url.query == nil, url.fragment == nil, url.path.isEmpty || url.path == "/" else {
        fatalError("Official builds require an explicit TALLY_CLOUD_URL HTTPS origin")
    }
}
let edition: SwiftSetting = .define(official ? "TALLY_OFFICIAL" : "TALLY_OPENSOURCE")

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
        .package(name: "tally-shared-apple", path: official ? "../../packages/tally-shared-apple" : "../..")
    ],
    targets: [
        .target(
            name: "TallyMeetingCore",
            dependencies: [
                .product(name: "TallySharedCore", package: "tally-shared-apple")
            ],
            path: "Sources/TallyMeetingCore",
            swiftSettings: [
                edition,
                .swiftLanguageMode(.v6)
            ],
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
            ],
            path: "Sources/TallyMeeting",
            exclude: official ? [] : ["AI/MeetingCloudTransport.swift", "Listen/TallyRealtimeSTTClient.swift", "UI/CreditUsageList.swift"],
            swiftSettings: [
                edition,
                .swiftLanguageMode(.v6)
            ],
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
            ]
        ),
        .executableTarget(
            name: "TallyMeetingCLI",
            dependencies: [
                "TallyMeetingCore"
            ],
            path: "Sources/TallyMeetingCLI",
            swiftSettings: [
                edition,
                .swiftLanguageMode(.v6)
            ],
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
            swiftSettings: [
                edition,
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
