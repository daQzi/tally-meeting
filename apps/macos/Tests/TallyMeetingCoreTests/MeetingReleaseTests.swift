import CryptoKit
import Foundation
import Testing
@testable import TallyMeetingCore

struct MeetingReleaseTests {
    private let digest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    private func release(tag: String = "v0.10.0", repo: String = "tally-meeting", hash: String? = nil, preview: Bool = false) -> MeetingRelease {
        let name = "Tally-Meeting-\(tag)-macOS-arm64.zip"
        let asset = MeetingRelease.Asset(name: name, browser_download_url: "https://github.com/daQzi/\(repo)/releases/download/\(tag)/\(name)", size: 3, digest: hash ?? digest)
        return MeetingRelease(tag_name: tag, draft: false, prerelease: preview, assets: [asset], body: nil)
    }

    @Test func onlyNewerOfficialPackages() throws {
        #expect(try release().package(current: "0.9.9", architecture: "arm64") != nil)
        #expect(try release().package(current: "0.10.0", architecture: "arm64") == nil)
        #expect(try release().package(current: "1.0.0", architecture: "arm64") == nil)
        for candidate in [release(tag: "v0.10.0-beta"), release(repo: "tally-agent"), release(hash: ""), release(preview: true)] {
            #expect(throws: URLError.self) { try candidate.package(current: "0.7.0", architecture: "arm64") }
        }
        #expect(throws: URLError.self) { try release().package(current: "0.7.0", architecture: "x86_64") }
    }

    @Test func verifiesDownloadedBytes() throws {
        let candidate = try release().package(current: "0.7.0", architecture: "arm64")
        let package = try #require(candidate)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        try package.verify(Data(contentsOf: file))
        try Data("xyz".utf8).write(to: file)
        #expect(throws: URLError.self) { try package.verify(Data(contentsOf: file)) }
    }
    @Test func channelsAndSemanticOrdering() throws {
        let items = [release(tag: "v1.0.0-beta.10", preview: true), release(tag: "v1.0.0-beta.2", preview: true),
                     release(tag: "v1.0.0-beta.01"), release(tag: "v0.10.0")]
        #expect(try MeetingRelease.newest(items, current: "0.9.0", beta: false)?.version == "0.10.0")
        #expect(try MeetingRelease.newest(items, current: "0.9.0", beta: true)?.version == "1.0.0-beta.10")
        #expect(try MeetingRelease.newest(items, current: "1.0.0", beta: true) == nil)
        #expect(try MeetingRelease.newest([release()], current: "0.10.0-beta.2", beta: false)?.version == "0.10.0")
        #expect(throws: URLError.self) { try release().feed() }
        #expect(throws: URLError.self) { try release().manifest() }
        #expect(throws: URLError.self) { try MeetingVersion("1.0.0-beta/../../remote") }
    }

    @Test func policyIsBoundToReleaseDigestBuildAndChannel() throws {
        func policy(tag: String = "v0.10.0", minimum: String = "0.9.0") throws -> (MeetingRelease, Data) {
            let data = try JSONSerialization.data(withJSONObject: [
                "tag_name": tag, "build": 20015,
                "minimum_supported_versions": ["stable": ["macos": minimum], "beta": ["windows": "0.9.1"]]
            ])
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let asset = MeetingRelease.Asset(name: "latest.json",
                browser_download_url: "https://github.com/daQzi/tally-meeting/releases/download/v0.10.0/latest.json",
                size: data.count, digest: "sha256:" + sha)
            return (MeetingRelease(tag_name: "v0.10.0", draft: false, prerelease: false, assets: [asset], body: nil), data)
        }
        let (item, bytes) = try policy()
        #expect(try item.policy(bytes, current: "0.8.0", build: 20012, beta: false).minimum == "0.9.0")
        #expect(try item.policy(bytes, current: "0.9.0", build: 20012, beta: false).minimum == nil)
        #expect(try item.policy(bytes, current: "0.8.0", build: 20012, beta: true).minimum == nil)
        #expect(throws: URLError.self) { try item.policy(bytes, current: "0.8.0", build: 20015, beta: false) }
        #expect(throws: URLError.self) { try item.policy(bytes + Data([0]), current: "0.8.0", build: 20012, beta: false) }
        for (bad, data) in try [policy(tag: "v0.9.9"), policy(minimum: "0.11.0"), policy(minimum: "0.9.0-beta")] {
            #expect(throws: URLError.self) { try bad.policy(data, current: "0.8.0", build: 20012, beta: false) }
        }
        #expect(MeetingRelease.requiresUpdate(current: "0.9.0-beta.1", minimum: "0.9.0"))
        #expect(!MeetingRelease.requiresUpdate(current: "0.9.0", minimum: "0.9.0"))
    }

    @Test func busyOrUnsavedMeetingsAlwaysBlockInstallation() {
        func blocked(ready: Bool = true, paused: Bool = false, writes: Int = 0,
                     chat: Bool = false, sending: Bool = false) -> Bool {
            MeetingRelease.blocksInstallation(canStartRecording: ready, paused: paused, pendingWrites: writes,
                                              historyChat: chat, sendingWebhook: sending)
        }
        #expect(!blocked())
        #expect(blocked(ready: false))
        #expect(blocked(paused: true))
        #expect(blocked(writes: 1))
        #expect(blocked(chat: true))
        #expect(blocked(sending: true))
    }
}
