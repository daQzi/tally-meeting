import Foundation
import Testing
@testable import TallyMeetingCore

struct MeetingReleaseTests {
    private let digest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    private func release(tag: String = "v0.10.0", repo: String = "tally-meeting", hash: String? = nil, preview: Bool = false) -> MeetingRelease {
        let name = "Tally-Meeting-\(tag)-macOS-arm64.dmg"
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
        try package.verify(file)
        try Data("xyz".utf8).write(to: file)
        #expect(throws: URLError.self) { try package.verify(file) }
    }
}
