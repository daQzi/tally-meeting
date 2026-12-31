import CryptoKit
import Foundation

// Compare numeric prerelease identifiers numerically (beta.10 > beta.2).
struct MeetingVersion: Comparable {
    let numbers: [Int]
    let preview: [String]

    init(_ raw: String) throws {
        let parts = raw.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let main = parts.first else { throw URLError(.badServerResponse) }
        numbers = try main.components(separatedBy: ".").map {
            guard let n = Int($0), n >= 0, String(n) == $0 else { throw URLError(.badServerResponse) }
            return n
        }
        preview = parts.count == 2 ? parts[1].components(separatedBy: ".") : []
        guard numbers.count == 3, preview.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
                && !(part.count > 1 && part.first == "0" && part.allSatisfy(\.isNumber))
        }) else { throw URLError(.badServerResponse) }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.numbers != rhs.numbers { return lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
        if lhs.preview.isEmpty != rhs.preview.isEmpty { return rhs.preview.isEmpty }
        for (a, b) in zip(lhs.preview, rhs.preview) where a != b {
            let numeric = a.allSatisfy(\.isNumber)
            if numeric != b.allSatisfy(\.isNumber) { return numeric }
            if numeric && a.count != b.count { return a.count < b.count }
            return a < b
        }
        return lhs.preview.count < rhs.preview.count
    }
}

public struct MeetingRelease: Decodable, Sendable {
    public struct Asset: Decodable, Sendable {
        let name: String
        let browser_download_url: String
        let size: Int
        let digest: String?
    }

    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
    public let body: String?
    public var version: String { String(tag_name.dropFirst()) }
    public static let list = "https://api.github.com/repos/daQzi/tally-meeting/releases"
    public static let latest = list + "/latest"

    public struct Package: Sendable {
        public let url: URL
        public let size: Int
        let digest: String

        public func verify(_ data: Data) throws {
            guard data.count == size,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
                throw URLError(.cannotDecodeContentData)
            }
        }
    }

    public static func newest(_ releases: [Self], current: String, beta: Bool) throws -> Self? {
        var best = try MeetingVersion(current)
        var result: Self?
        for release in releases where !release.draft && release.tag_name.hasPrefix("v") {
            guard let candidate = try? MeetingVersion(release.version), candidate > best,
                  beta || (!release.prerelease && candidate.preview.isEmpty) else { continue }
            best = candidate
            result = release
        }
        return result
    }

    public func package(current: String, architecture: String, beta: Bool = false) throws -> Package? {
        let candidate = try MeetingVersion(version)
        guard !draft, tag_name.hasPrefix("v"), beta || (!prerelease && candidate.preview.isEmpty),
              ["arm64", "x86_64"].contains(architecture) else { throw URLError(.badServerResponse) }
        guard try MeetingVersion(current) < candidate else { return nil }
        return try asset("Tally-Meeting-\(tag_name)-macOS-\(architecture).zip")
    }

    public func feed() throws -> Package { try asset("appcast.xml", limit: 1_048_576) }
    public func manifest() throws -> Package { try asset("latest.json", limit: 65_536) }

    private func asset(_ filename: String, limit: Int = 536_870_912) throws -> Package {
        let expected = "https://github.com/daQzi/tally-meeting/releases/download/\(tag_name)/\(filename)"
        let matches = assets.filter { $0.name == filename }
        guard matches.count == 1, let asset = matches.first, asset.browser_download_url == expected,
              let url = URL(string: expected), (1...limit).contains(asset.size),
              let digest = asset.digest, digest.hasPrefix("sha256:"), digest.count == 71,
              digest.dropFirst(7).allSatisfy({ $0.isHexDigit }) else { throw URLError(.badServerResponse) }
        return Package(url: url, size: asset.size, digest: String(digest.dropFirst(7)).lowercased())
    }

    private struct Policy: Decodable, Sendable {
        let tag_name: String
        let build: Int
        let minimum_supported_versions: [String: [String: String]]
    }

    public func policy(_ data: Data, current: String, build: Int, beta: Bool) throws -> (build: Int, minimum: String?) {
        try manifest().verify(data)
        let policy = try JSONDecoder().decode(Policy.self, from: data)
        guard policy.tag_name == tag_name, policy.build > build else { throw URLError(.badServerResponse) }
        guard let minimum = policy.minimum_supported_versions[beta ? "beta" : "stable"]?["macos"] else {
            return (policy.build, nil)
        }
        let floor = try MeetingVersion(minimum)
        guard try floor <= MeetingVersion(version), beta || floor.preview.isEmpty else { throw URLError(.badServerResponse) }
        return (policy.build, try MeetingVersion(current) < floor ? minimum : nil)
    }

    public static func blocksInstallation(canStartRecording: Bool, paused: Bool, pendingWrites: Int,
                                          historyChat: Bool, sendingWebhook: Bool) -> Bool {
        !canStartRecording || paused || pendingWrites > 0 || historyChat || sendingWebhook
    }

    public static func requiresUpdate(current: String, minimum: String?) -> Bool {
        guard let minimum, let floor = try? MeetingVersion(minimum), let installed = try? MeetingVersion(current) else { return false }
        return installed < floor
    }
}
