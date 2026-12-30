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

    @Test("Cloud transcription requires membership, explicit speech consent, quota and a matching route")
    func speechAccess() throws {
        let json = #"{"credits":{"can_ai":true,"can_stt":true,"monthly_remaining":99,"monthly_limit":300},"data":[{"id":"tally-stt-realtime","enabled":false},{"id":"tally-stt-offline","enabled":true,"credits_per_minute":3}]}"#
        var catalog = try JSONDecoder().decode(MeetingCloudCatalog.self, from: Data(json.utf8))
        let speechOnly = MeetingCloudConsent(stt: true)
        let access = MeetingSpeechAccess(entitled: true, catalog: catalog)
        #expect(access.canEnable)
        #expect(!access.permits(.realtime, consent: speechOnly))
        #expect(!access.permits(.file, consent: .init(ai: true)))
        #expect(access.permits(.file, consent: speechOnly))
        #expect(access.creditsPerMinute(.file) == 3)
        #expect(access.creditsPerMinute(.realtime) == nil)
        #expect(!MeetingSpeechAccess(entitled: false, catalog: catalog).canEnable)
        #expect(!MeetingSpeechAccess(entitled: nil, catalog: catalog).canEnable)
        #expect(!MeetingSpeechAccess(entitled: true, catalog: nil).canEnable)
        catalog.credits.monthly_remaining = 0
        #expect(!MeetingSpeechAccess(entitled: true, catalog: catalog).permits(.file, consent: speechOnly))
    }

    @Test("Product switches, free plans and provider changes affect only their own feature")
    func providerConsent() throws {
        let json = """
        {"credits":{"can_ai":true,"can_stt":true,"monthly_remaining":45,"monthly_limit":300},"data":[
          {"id":"tally-fast","enabled":true,"service_enabled":true,"provider_label":"Text","base_credits":3},
          {"id":"tally-stt-offline","enabled":true,"service_enabled":false,"provider_label":"Disabled","credits_per_minute":9},
          {"id":"tally-stt-realtime","enabled":true,"service_enabled":true,"provider_label":"Voice","credits_per_minute":4}]}
        """
        let decode: (String) throws -> MeetingCloudCatalog = { try JSONDecoder().decode(MeetingCloudCatalog.self, from: Data($0.utf8)) }
        let catalog = try decode(json)
        #expect(catalog.providers(speech: true) == ["Voice"])
        #expect(catalog.providers(speech: false) == ["Text"])
        let live = MeetingSpeechAccess(entitled: true, catalog: catalog)
        #expect(live.available(.realtime) && !live.available(.file))
        var saved = try JSONDecoder().decode(MeetingCloudConsent.self, from: Data(#"{"ai":true,"stt":true}"#.utf8))
        #expect(saved.validated(for: catalog).stt == false)
        saved.aiProviders = ["Text"]
        saved.sttProviders = ["Voice"]
        #expect(saved.validated(for: catalog) == saved)
        let changed = try decode(json.replacingOccurrences(of: "Voice", with: "Another"))
        #expect(!saved.validated(for: changed).stt && saved.validated(for: changed).ai)
        let noRate = try decode(json.replacingOccurrences(of: "minute\":4", with: "minute\":0"))
        #expect(!MeetingSpeechAccess(entitled: true, catalog: noRate).canEnable)
        let free = try decode(json.replacingOccurrences(of: "enabled\":true,\"service", with: "enabled\":false,\"service"))
        #expect(free.configured(speech: true) && !free.available("tally-stt-realtime"))
        let disabled = try decode(json.replacingOccurrences(of: "service_enabled\":true", with: "service_enabled\":false"))
        #expect(!disabled.configured(speech: true) && !disabled.configured(speech: false))
        var depleted = catalog
        depleted.credits.monthly_remaining = 0
        for speech in [true, false] {
            #expect(MeetingCloudOption(speech: speech, entitled: nil, catalog: free) == .unavailable)
            #expect(MeetingCloudOption(speech: speech, entitled: false, catalog: nil) == .unavailable)
            #expect(MeetingCloudOption(speech: speech, entitled: false, catalog: disabled) == .unavailable)
            #expect(MeetingCloudOption(speech: speech, entitled: false, catalog: free) == .upgrade)
            #expect(MeetingCloudOption(speech: speech, entitled: true, catalog: depleted) == .exhausted)
            #expect(MeetingCloudOption(speech: speech, entitled: true, catalog: catalog) == .available)
        }
        #expect(MeetingCloudOption(speech: true, entitled: true, catalog: noRate) == .unavailable)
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
