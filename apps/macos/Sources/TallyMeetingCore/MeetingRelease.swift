import Foundation
import CryptoKit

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
    public static let latest = "https://api.github.com/repos/daQzi/tally-meeting/releases/latest"

    public struct Package: Sendable {
        public let url: URL
        public let size: Int
        let digest: String

        public func verify(_ file: URL) throws {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            guard data.count == size,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
                throw URLError(.cannotDecodeContentData)
            }
        }
    }

    private func components(_ raw: String) throws -> [Int] {
        let parts = raw.components(separatedBy: ".")
        guard parts.count == 3 else { throw URLError(.badServerResponse) }
        return try parts.map {
            guard let n = Int($0), n >= 0, String(n) == $0 else { throw URLError(.badServerResponse) }
            return n
        }
    }

    public func package(current: String, architecture: String) throws -> Package? {
        guard !draft, !prerelease, tag_name.hasPrefix("v"), ["arm64", "x86_64"].contains(architecture) else {
            throw URLError(.badServerResponse)
        }
        guard try components(current).lexicographicallyPrecedes(components(version)) else { return nil }
        let filename = "Tally-Meeting-\(tag_name)-macOS-\(architecture).dmg"
        let expected = "https://github.com/daQzi/tally-meeting/releases/download/\(tag_name)/\(filename)"
        let matches = assets.filter { $0.name == filename }
        guard matches.count == 1, let asset = matches.first, asset.browser_download_url == expected,
              let url = URL(string: expected), (1...536_870_912).contains(asset.size),
              let digest = asset.digest, digest.hasPrefix("sha256:"), digest.count == 71,
              digest.dropFirst(7).allSatisfy({ $0.isHexDigit }) else { throw URLError(.badServerResponse) }
        return Package(url: url, size: asset.size, digest: String(digest.dropFirst(7)).lowercased())
    }
}
