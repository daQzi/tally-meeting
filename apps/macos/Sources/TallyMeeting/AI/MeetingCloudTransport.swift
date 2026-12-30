import Foundation
import Security
import TallyMeetingCore
import TallySharedCore

/// Dedicated to Meeting's canonical gateway. No cookies, redirects, or implicit trust of other origins.
enum MeetingCloudTransport {
    @MainActor static var onCharge: ((String, Int) -> Void)?
    static let cloud = PinnedCACloudTransport.shared.loadCloudConfig().cloudURL
    static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 11_000
        return URLSession(configuration: cfg, delegate: GatewayTrust(), delegateQueue: nil)
    }()

    static func request(_ suffix: String, token: String) throws -> URLRequest {
        var parts = URLComponents(string: cloud + "/v1/products/tally/ai/v1/" + suffix)
        if suffix == "audio/realtime" { parts?.scheme = "wss" }
        guard !token.isEmpty, let url = parts?.url,
              MeetingCloudEndpoint.matches(url, cloud: cloud, suffix: suffix) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
        return req
    }

    static func fetchCatalog(token: String) async throws -> MeetingCloudCatalog {
        try await get("models", token: token)
    }

    struct Entitlement: Decodable {
        let capabilities: [String: Bool]
        let trial_available: Bool
        let expires_at: String?
        let status: String

        var active: Bool {
            guard status == "active" || status == "trialing" else { return false }
            guard let expires_at else { return true }
            let expires = (try? Date(expires_at, strategy: .iso8601)) ?? (try? Date(expires_at, strategy: .iso8601.time(includingFractionalSeconds: true)))
            return (expires ?? .distantPast) > Date()
        }
        var ai: Bool { active && capabilities["meeting_cloud_ai"] == true }
        var stt: Bool { active && capabilities["meeting_cloud_stt"] == true }
    }

    static func membership(token: String, claimTrial: Bool = false) async throws -> Entitlement {
        guard !token.isEmpty, cloud.hasPrefix("https://"), MeetingCloudEndpoint.origin(cloud) != nil else {
            throw URLError(.badURL)
        }
        let base = cloud + "/v1/products/tally/"
        guard let url = URL(string: base + (claimTrial ? "trials" : "entitlements?scope=meeting")) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if claimTrial {
            req.httpMethod = "POST"
            req.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(#"{"offer_id":"meeting_trial"}"#.utf8)
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        if claimTrial { return try await membership(token: token) }
        return try JSONDecoder().decode(Entitlement.self, from: data)
    }

    static func fetchUsage(token: String) async throws -> MeetingUsageHistory {
        try await get("usage", token: token)
    }

    private static func get<Value: Decodable>(_ suffix: String, token: String) async throws -> Value {
        var req = try request(suffix, token: token)
        req.timeoutInterval = 10
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Value.self, from: data)
    }

    private final class GatewayTrust: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let anchors: [SecCertificate]

        override init() {
            let env = ProcessInfo.processInfo.environment
            let bundle = Bundle.main
            let stored = ["cloud_endpoints", "default_endpoints"].compactMap { name -> [String]? in
                guard let url = bundle.url(forResource: name, withExtension: "json"),
                      let data = try? Data(contentsOf: url),
                      let map = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
                return map["pinned_ca_origins"] as? [String]
            }.first ?? []
            let custom = env["TALLY_PINNED_CA_ORIGINS"]?.split { $0 == "," || $0 == ";" || $0.isWhitespace }.map(String.init) ?? []
            let origins = custom.isEmpty ? stored : custom
            let allowed = origins.compactMap(MeetingCloudEndpoint.origin).contains { $0 == MeetingCloudEndpoint.origin(cloud) }
            var texts: [String] = []
            if allowed, let url = bundle.url(forResource: "custom-ca", withExtension: "pem"),
               let text = try? String(contentsOf: url, encoding: .utf8) { texts.append(text) }
            if allowed, let value = env["TALLY_CUSTOM_CA_PEM"], !value.isEmpty {
                if value.contains("-----BEGIN CERTIFICATE-----") { texts.append(value) }
                else if let text = try? String(contentsOfFile: value, encoding: .utf8) { texts.append(text) }
            }
            anchors = texts.flatMap { $0.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst() }
                .compactMap { part in
                    guard let end = part.range(of: "-----END CERTIFICATE-----"),
                          let data = Data(base64Encoded: String(part[..<end.lowerBound].filter { !$0.isWhitespace })) else { return nil }
                    return SecCertificateCreateWithData(nil, data as CFData)
                }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let space = challenge.protectionSpace
            guard !anchors.isEmpty, space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = space.serverTrust, let expected = URLComponents(string: cloud),
                  expected.host?.lowercased() == space.host.lowercased(), (expected.port ?? 443) == space.port,
                  ["https", "wss"].contains(space.protocol?.lowercased() ?? "") else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            guard SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, false) == errSecSuccess,
                  SecTrustEvaluateWithError(trust, nil) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }
}
