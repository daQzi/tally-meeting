import Foundation
import TallyMeetingCore
import TallySharedCore
import Testing

struct ManagedGatewayTests {
    @Test("CLI and GUI share only their own edition's storage")
    func editionIsolation() {
        let directory = MeetingCLIAndMCPCore.defaultMeetingDatabaseURL().deletingLastPathComponent().lastPathComponent
        #if TALLY_DEV
        #expect(directory == "TallyMeetingDev")
        #expect(MeetingEdition.bundleID == "app.tally.meeting.dev")
        #expect(MeetingEdition.notesFolder == "Tally Notes Dev")
        #elseif TALLY_OFFICIAL
        #expect(directory == "TallyMeeting")
        #expect(MeetingEdition.bundleID == "app.tally.meeting")
        #else
        #expect(directory == "TallyMeetingOpenSource")
        #expect(MeetingEdition.bundleID == "app.tally.meeting.opensource")
        #endif
    }

    #if TALLY_OFFICIAL
    @Test("Restored sessions survive network failures and unprivileged responses, but expire on authenticated 401",
          arguments: [0, 200, 401, 403, 503])
    @MainActor func restoredSession(status: Int) async throws {
        let namespace = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(namespace)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = KeychainSecretStore(service: namespace, localStore: LocalEncryptedSecretStore(directoryURL: dir))
        let profile = CloudUserProfile(id: "test", displayName: "test", identifier: "test")
        let json = String(decoding: try JSONEncoder().encode(profile), as: UTF8.self)
        try #require(store.saveSecret(UUID().uuidString, account: KeychainSecretStore.cloudAccessTokenAccount))
        try #require(store.saveSecret(json, account: KeychainSecretStore.cloudUserProfileAccount))
        let account = MeetingCloudSession.makeAccount(secretStore: store,
            config: CloudConfig(cloudURL: "https://cloud.example.test"), defaultsKeyPrefix: namespace) {
                _, url, headers, _, _ in
                if url.hasSuffix("/v1/me"), headers["Authorization"] != nil {
                    return CloudHTTPWireResult(status: status, body: #"{"account_id":"test","masked_email":"updated"}"#, error: "")
                }
                // Public offer failures and a rejected logout must not invalidate another session or recurse.
                return CloudHTTPWireResult(status: headers["Authorization"] == nil || url.hasSuffix("/v1/auth/logout") ? 401 : 503,
                                           body: "", error: "")
            }
        try #require(account.isAuthenticated)
        await account.syncAccountStateSilently()
        #expect(account.requiresLoginGate == (status == 401))
        #expect(store.readSecret(account: KeychainSecretStore.cloudAccessTokenAccount).isEmpty == (status == 401))
        if status == 200 { #expect(account.user?.identifier == "updated") }
    }

    @Test("Managed endpoints require an exact TLS origin, path and protocol")
    func exactOrigin() throws {
        let cloud = "https://cloud.example.test"
        let path = "/v1/products/tally/ai/v1/audio/realtime"
        for origin in ["wss://cloud.example.test", "wss://cloud.example.test:443"] {
            let url = try #require(URL(string: origin + path))
            #expect(MeetingCloudEndpoint.matches(url, cloud: cloud, suffix: "audio/realtime"))
        }
        for origin in ["ws://cloud.example.test", "wss://cloud.example.test:8443", "wss://cloud.example.test.invalid", "wss://user@cloud.example.test"] {
            let url = try #require(URL(string: origin + path))
            #expect(!MeetingCloudEndpoint.matches(url, cloud: cloud, suffix: "audio/realtime"))
        }
    }

    #endif
    @Test("No implicit consent and no STT route when only AI is granted")
    func managedChoices() throws {
        let config = try JSONDecoder().decode(ListenSettingsConfig.self, from: Data("{}".utf8))
        #expect(!config.useTallyCloudManagedSTT && !config.useTallyCloudManagedAI)
        let json = #"{"credits":{"can_ai":true,"can_stt":false,"monthly_remaining":99,"monthly_limit":300,"daily_warning":false},"data":[{"id":"tally-fast","enabled":true},{"id":"tally-pro","enabled":false},{"id":"tally-stt-realtime","enabled":true}]}"#
        let catalog = try JSONDecoder().decode(MeetingCloudCatalog.self, from: Data(json.utf8))
        #expect(catalog.available("tally-fast"))
        #expect(!catalog.available("tally-pro"))
        #expect(!catalog.available("tally-stt-realtime"))
    }

    @Test("VAD preserves capture time across silence, flushes the last word and sends big-endian headers")
    func vadTiming() throws {
        var gate = RealtimeAudioGate()
        let silence = Array(repeating: Float(0), count: 1600)
        let speech = Array(repeating: Float(0.5), count: 1600)
        for n in 1...20 {
            #expect(gate.append(silence, elapsedMS: n * 100).isEmpty)
        }
        let start = gate.append(speech, elapsedMS: 2100)
        #expect(start.count == 4)
        guard case .audio(let first) = start.first, case .audio(let spoken) = start.last else {
            Issue.record("Expected 300 ms of pre-roll"); return
        }
        #expect(first.sequence == 1 && first.captureOffsetMS == 1700)
        #expect(spoken.bytes.count == 3216)
        #expect(Array(spoken.bytes.prefix(18)) == [0,0,0,0,0,0,0,4, 0,0,0,0,0,0,7,208, 0,64])
        let trailing = (22...40).flatMap { gate.append(silence, elapsedMS: $0 * 100) }
        guard case .commit = trailing.last else { Issue.record("Missing endpoint"); return }
        #expect(gate.append(Array(speech.prefix(320)), elapsedMS: 61_020).isEmpty)
        let ending = gate.finish()
        guard case .audio(let last) = ending.first else { Issue.record("Missing tail"); return }
        #expect(last.captureOffsetMS == 61_000)
        #expect(last.sequence == 17)
    }
}
