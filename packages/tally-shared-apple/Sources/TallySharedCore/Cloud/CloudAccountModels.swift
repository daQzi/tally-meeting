import Foundation

public struct CloudNetworkConfig: Codable, Sendable, Equatable {
    public let coordURL: String
    public let directDomains: [String]

    public init(coordURL: String = "", directDomains: [String] = []) {
        self.coordURL = coordURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.directDomains = directDomains
    }

    enum CodingKeys: String, CodingKey {
        case coordURL = "coord_url"
        case directDomains = "direct_domains"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        coordURL = (try c.decodeIfPresent(String.self, forKey: .coordURL) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        directDomains = try c.decodeIfPresent([String].self, forKey: .directDomains) ?? []
    }
}

public struct CloudConfig: Codable, Sendable, Equatable {
    public let cloudURL: String
    public let entitlementPubkeyB64: String

    public init(cloudURL: String = "", entitlementPubkeyB64: String = "") {
        self.cloudURL = cloudURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.entitlementPubkeyB64 = entitlementPubkeyB64.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isEnabled: Bool {
        !cloudURL.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case cloudURL = "cloud_url"
        case entitlementPubkeyB64 = "cloud_entitlement_pubkey"
    }
}

public enum MembershipPlan: String, Codable, Sendable, Equatable {
    case free
    case pro

    public var badgeLabel: String {
        rawValue.uppercased()
    }
}

public enum RelayProfileKind: String, Codable, Sendable, Equatable {
    case economy
    case pro
}

public struct CloudUserProfile: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let identifier: String
    public let email: String
    public let phone: String
    public let avatarURL: String

    public init(
        id: String,
        displayName: String,
        identifier: String,
        email: String = "",
        phone: String = "",
        avatarURL: String = ""
    ) {
        self.id = id
        self.displayName = displayName
        self.identifier = identifier
        self.email = email
        self.phone = phone
        self.avatarURL = avatarURL
    }

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case identifier
        case email
        case phone
        case avatarURL = "avatar_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        identifier = try c.decodeIfPresent(String.self, forKey: .identifier) ?? ""
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        phone = try c.decodeIfPresent(String.self, forKey: .phone) ?? ""
        avatarURL = try c.decodeIfPresent(String.self, forKey: .avatarURL) ?? ""
    }
}

public struct SignedEntitlementEnvelope: Codable, Sendable, Equatable {
    public let payloadB64: String
    public let signatureB64: String
    public let keyID: String

    public init(payloadB64: String, signatureB64: String, keyID: String = "k1") {
        self.payloadB64 = payloadB64
        self.signatureB64 = signatureB64
        self.keyID = keyID
    }

    enum CodingKeys: String, CodingKey {
        case payloadB64 = "payload_b64"
        case signatureB64 = "signature_b64"
        case keyID = "key_id"
    }
}

public struct EntitlementFeatures: Codable, Sendable, Equatable {
    public let managedAI: Bool
    public let managedSTT: Bool
    public let proRelay: Bool
    public let accountDeviceSync: Bool
    public let cloudBlindPush: Bool
    public let mobileTeleprompter: Bool
    public let highFPS: Bool
    public let highFPSLimitedFree: Bool
    public let voiceInput: Bool
    public let voiceInputLimitedFree: Bool

    public init(
        managedAI: Bool = true,
        managedSTT: Bool = true,
        proRelay: Bool = false,
        accountDeviceSync: Bool = true,
        cloudBlindPush: Bool = true,
        mobileTeleprompter: Bool = true,
        highFPS: Bool = true,
        highFPSLimitedFree: Bool = false,
        voiceInput: Bool = true,
        voiceInputLimitedFree: Bool = false
    ) {
        self.managedAI = managedAI
        self.managedSTT = managedSTT
        self.proRelay = proRelay
        self.accountDeviceSync = accountDeviceSync
        self.cloudBlindPush = cloudBlindPush
        self.mobileTeleprompter = mobileTeleprompter
        self.highFPS = highFPS
        self.highFPSLimitedFree = highFPSLimitedFree
        self.voiceInput = voiceInput
        self.voiceInputLimitedFree = voiceInputLimitedFree
    }

    enum CodingKeys: String, CodingKey {
        case managedAI = "managed_ai"
        case managedSTT = "managed_stt"
        case proRelay = "pro_relay"
        case accountDeviceSync = "account_device_sync"
        case cloudBlindPush = "cloud_blind_push"
        case mobileTeleprompter = "mobile_teleprompter"
        case highFPS = "high_fps"
        case highFPSLimitedFree = "high_fps_limited_free"
        case voiceInput = "voice_input"
        case voiceInputLimitedFree = "voice_input_limited_free"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        managedAI = try c.decodeIfPresent(Bool.self, forKey: .managedAI) ?? true
        managedSTT = try c.decodeIfPresent(Bool.self, forKey: .managedSTT) ?? true
        proRelay = try c.decodeIfPresent(Bool.self, forKey: .proRelay) ?? false
        accountDeviceSync = try c.decodeIfPresent(Bool.self, forKey: .accountDeviceSync) ?? true
        cloudBlindPush = try c.decodeIfPresent(Bool.self, forKey: .cloudBlindPush) ?? true
        mobileTeleprompter = try c.decodeIfPresent(Bool.self, forKey: .mobileTeleprompter) ?? true
        highFPS = try c.decodeIfPresent(Bool.self, forKey: .highFPS) ?? true
        highFPSLimitedFree = try c.decodeIfPresent(Bool.self, forKey: .highFPSLimitedFree) ?? false
        voiceInput = try c.decodeIfPresent(Bool.self, forKey: .voiceInput) ?? true
        voiceInputLimitedFree = try c.decodeIfPresent(Bool.self, forKey: .voiceInputLimitedFree) ?? false
    }
}

public struct EntitlementLimits: Codable, Sendable, Equatable {
    public let maxSyncedHosts: Int
    public let maxSyncedMobiles: Int
    public let relayProfile: RelayProfileKind
    public let relayMaxBitrateBps: Int
    public let relayMaxFPS: Int
    public let relayMaxLongEdge: Int
    public let dailyRemoteCommands: Int
    public let dailyPushLimit: Int
    public let teleprompterFreeMinutes: Int

    public init(
        maxSyncedHosts: Int = 1,
        maxSyncedMobiles: Int = 1,
        relayProfile: RelayProfileKind = .economy,
        relayMaxBitrateBps: Int = 1_500_000,
        relayMaxFPS: Int = 20,
        relayMaxLongEdge: Int = 1600,
        dailyRemoteCommands: Int = 20,
        dailyPushLimit: Int = 30,
        teleprompterFreeMinutes: Int = 5
    ) {
        self.maxSyncedHosts = maxSyncedHosts
        self.maxSyncedMobiles = maxSyncedMobiles
        self.relayProfile = relayProfile
        self.relayMaxBitrateBps = relayMaxBitrateBps
        self.relayMaxFPS = relayMaxFPS
        self.relayMaxLongEdge = relayMaxLongEdge
        self.dailyRemoteCommands = dailyRemoteCommands
        self.dailyPushLimit = dailyPushLimit
        self.teleprompterFreeMinutes = teleprompterFreeMinutes
    }

    enum CodingKeys: String, CodingKey {
        case maxSyncedHosts = "max_synced_hosts"
        case maxSyncedMobiles = "max_synced_mobiles"
        case relayProfile = "relay_profile"
        case relayMaxBitrateBps = "relay_max_bitrate_bps"
        case relayMaxFPS = "relay_max_fps"
        case relayMaxLongEdge = "relay_max_long_edge"
        case dailyRemoteCommands = "daily_remote_commands"
        case dailyPushLimit = "daily_push_limit"
        case teleprompterFreeMinutes = "teleprompter_free_minutes"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        maxSyncedHosts = try c.decodeIfPresent(Int.self, forKey: .maxSyncedHosts) ?? 1
        maxSyncedMobiles = try c.decodeIfPresent(Int.self, forKey: .maxSyncedMobiles) ?? 1
        relayProfile = try c.decodeIfPresent(RelayProfileKind.self, forKey: .relayProfile) ?? .economy
        relayMaxBitrateBps = try c.decodeIfPresent(Int.self, forKey: .relayMaxBitrateBps) ?? 1_500_000
        relayMaxFPS = try c.decodeIfPresent(Int.self, forKey: .relayMaxFPS) ?? 20
        relayMaxLongEdge = try c.decodeIfPresent(Int.self, forKey: .relayMaxLongEdge) ?? 1600
        dailyRemoteCommands = try c.decodeIfPresent(Int.self, forKey: .dailyRemoteCommands) ?? 20
        dailyPushLimit = try c.decodeIfPresent(Int.self, forKey: .dailyPushLimit) ?? 30
        teleprompterFreeMinutes = try c.decodeIfPresent(Int.self, forKey: .teleprompterFreeMinutes) ?? 5
    }
}

public struct EntitlementUsage: Codable, Sendable, Equatable {
    public let aiCreditsUsed: Int
    public let aiCreditsTotal: Int
    public let sttMinutesUsed: Int
    public let sttMinutesTotal: Int
    public let remoteCommandsToday: Int
    public let syncedDevicesCount: Int

    public init(
        aiCreditsUsed: Int = 0,
        aiCreditsTotal: Int = 30,
        sttMinutesUsed: Int = 0,
        sttMinutesTotal: Int = 30,
        remoteCommandsToday: Int = 0,
        syncedDevicesCount: Int = 1
    ) {
        self.aiCreditsUsed = aiCreditsUsed
        self.aiCreditsTotal = aiCreditsTotal
        self.sttMinutesUsed = sttMinutesUsed
        self.sttMinutesTotal = sttMinutesTotal
        self.remoteCommandsToday = remoteCommandsToday
        self.syncedDevicesCount = syncedDevicesCount
    }

    enum CodingKeys: String, CodingKey {
        case aiCreditsUsed = "ai_credits_used"
        case aiCreditsTotal = "ai_credits_total"
        case sttMinutesUsed = "stt_minutes_used"
        case sttMinutesTotal = "stt_minutes_total"
        case remoteCommandsToday = "remote_commands_today"
        case syncedDevicesCount = "synced_devices_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aiCreditsUsed = try c.decodeIfPresent(Int.self, forKey: .aiCreditsUsed) ?? 0
        aiCreditsTotal = try c.decodeIfPresent(Int.self, forKey: .aiCreditsTotal) ?? 30
        sttMinutesUsed = try c.decodeIfPresent(Int.self, forKey: .sttMinutesUsed) ?? 0
        sttMinutesTotal = try c.decodeIfPresent(Int.self, forKey: .sttMinutesTotal) ?? 30
        remoteCommandsToday = try c.decodeIfPresent(Int.self, forKey: .remoteCommandsToday) ?? 0
        syncedDevicesCount = try c.decodeIfPresent(Int.self, forKey: .syncedDevicesCount) ?? 0
    }
}

public struct EntitlementPayload: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let userID: String
    public let plan: MembershipPlan
    public let planStatus: String
    public let periodEndMs: Int64
    public let issuedAtMs: Int64
    public let expiresAtMs: Int64
    public let graceUntilMs: Int64
    public let features: EntitlementFeatures
    public let limits: EntitlementLimits
    public let usage: EntitlementUsage

    public init(
        schemaVersion: Int = 1,
        userID: String,
        plan: MembershipPlan,
        planStatus: String = "active",
        periodEndMs: Int64 = 0,
        issuedAtMs: Int64,
        expiresAtMs: Int64,
        graceUntilMs: Int64,
        features: EntitlementFeatures = EntitlementFeatures(),
        limits: EntitlementLimits = EntitlementLimits(),
        usage: EntitlementUsage = EntitlementUsage()
    ) {
        self.schemaVersion = schemaVersion
        self.userID = userID
        self.plan = plan
        self.planStatus = planStatus
        self.periodEndMs = periodEndMs
        self.issuedAtMs = issuedAtMs
        self.expiresAtMs = expiresAtMs
        self.graceUntilMs = graceUntilMs
        self.features = features
        self.limits = limits
        self.usage = usage
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case userID = "user_id"
        case plan
        case planStatus = "plan_status"
        case periodEndMs = "period_end_ms"
        case issuedAtMs = "issued_at_ms"
        case expiresAtMs = "expires_at_ms"
        case graceUntilMs = "grace_until_ms"
        case features
        case limits
        case usage
    }

    public static func freeFallback(userID: String = "", nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> EntitlementPayload {
        EntitlementPayload(
            userID: userID,
            plan: .free,
            planStatus: "active",
            periodEndMs: 0,
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 86_400_000,
            graceUntilMs: nowMs + 3 * 86_400_000
        )
    }
}

public struct RelayTokenResponse: Codable, Sendable, Equatable {
    public let coordURL: String
    public let relayURL: String
    public let relayURLs: [String]
    public let relayAuthToken: String
    public let relayProfile: RelayProfileKind
    public let pushQuotaToken: String
    public let expiresAtMs: Int64
    public let udpRelayEnabled: Bool
    public let udpRelayPort: Int

    public init(
        coordURL: String,
        relayURL: String,
        relayURLs: [String] = [],
        relayAuthToken: String,
        relayProfile: RelayProfileKind = .economy,
        pushQuotaToken: String = "",
        expiresAtMs: Int64 = 0,
        udpRelayEnabled: Bool = true,
        udpRelayPort: Int = 7842
    ) {
        self.coordURL = coordURL
        self.relayURL = relayURL
        self.relayURLs = relayURLs
        self.relayAuthToken = relayAuthToken
        self.relayProfile = relayProfile
        self.pushQuotaToken = pushQuotaToken
        self.expiresAtMs = expiresAtMs
        self.udpRelayEnabled = udpRelayEnabled
        self.udpRelayPort = udpRelayPort
    }

    enum CodingKeys: String, CodingKey {
        case coordURL = "coord_url"
        case relayURL = "relay_url"
        case relayURLs = "relay_urls"
        case relayAuthToken = "relay_auth_token"
        case relayProfile = "relay_profile"
        case pushQuotaToken = "push_quota_token"
        case expiresAtMs = "expires_at_ms"
        case udpRelayEnabled = "udp_relay_enabled"
        case udpRelayPort = "udp_relay_port"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        coordURL = try c.decodeIfPresent(String.self, forKey: .coordURL) ?? ""
        relayURL = try c.decodeIfPresent(String.self, forKey: .relayURL) ?? ""
        relayURLs = try c.decodeIfPresent([String].self, forKey: .relayURLs) ?? []
        relayAuthToken = try c.decodeIfPresent(String.self, forKey: .relayAuthToken) ?? ""
        relayProfile = try c.decodeIfPresent(RelayProfileKind.self, forKey: .relayProfile) ?? .economy
        pushQuotaToken = try c.decodeIfPresent(String.self, forKey: .pushQuotaToken) ?? ""
        expiresAtMs = try c.decodeIfPresent(Int64.self, forKey: .expiresAtMs) ?? 0
        udpRelayEnabled = try c.decodeIfPresent(Bool.self, forKey: .udpRelayEnabled) ?? true
        udpRelayPort = try c.decodeIfPresent(Int.self, forKey: .udpRelayPort) ?? (udpRelayEnabled ? 7842 : 0)
    }
}

public struct CloudDeviceRegistration: Codable, Sendable, Equatable {
    public let deviceID: String
    public let endpointID: String
    public let deviceCode: String
    public let deviceName: String
    public let platform: String
    public let deviceRole: String
    public let appVersion: String
    public let lanHint: String
    public let tailscaleIP: String

    public init(
        deviceID: String,
        endpointID: String,
        deviceCode: String = "",
        deviceName: String,
        platform: String = "macos",
        deviceRole: String = "host",
        appVersion: String = "1.0.2",
        lanHint: String = "",
        tailscaleIP: String = ""
    ) {
        self.deviceID = deviceID
        self.endpointID = endpointID
        self.deviceCode = deviceCode
        self.deviceName = deviceName
        self.platform = platform
        self.deviceRole = deviceRole
        self.appVersion = appVersion
        self.lanHint = lanHint
        self.tailscaleIP = tailscaleIP
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case endpointID = "endpoint_id"
        case deviceCode = "device_code"
        case deviceName = "device_name"
        case platform
        case deviceRole = "device_role"
        case appVersion = "app_version"
        case lanHint = "lan_hint"
        case tailscaleIP = "tailscale_ip"
    }
}

public struct CloudDeviceItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { deviceID.isEmpty ? hostID : deviceID }
    public let deviceID: String
    public let hostID: String
    public let endpointID: String
    public let deviceCode: String
    public let deviceName: String
    public let platform: String
    public let deviceRole: String
    public let lanHint: String
    public let tailscaleIP: String
    public let online: Bool
    public let quotaState: String
    public let lastSeenMs: Int64

    public var isFrozenOverQuota: Bool {
        quotaState.lowercased() == "frozen_over_quota"
    }

    public init(
        deviceID: String,
        hostID: String = "",
        endpointID: String,
        deviceCode: String = "",
        deviceName: String,
        platform: String,
        deviceRole: String,
        lanHint: String = "",
        tailscaleIP: String = "",
        online: Bool = false,
        quotaState: String = "active",
        lastSeenMs: Int64 = 0
    ) {
        self.deviceID = deviceID
        self.hostID = hostID
        self.endpointID = endpointID
        self.deviceCode = deviceCode
        self.deviceName = deviceName
        self.platform = platform
        self.deviceRole = deviceRole
        self.lanHint = lanHint
        self.tailscaleIP = tailscaleIP
        self.online = online
        self.quotaState = quotaState
        self.lastSeenMs = lastSeenMs
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case hostID = "host_id"
        case endpointID = "endpoint_id"
        case deviceCode = "device_code"
        case deviceName = "device_name"
        case platform
        case deviceRole = "device_role"
        case lanHint = "lan_hint"
        case tailscaleIP = "tailscale_ip"
        case online
        case quotaState = "quota_state"
        case lastSeenMs = "last_seen_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? ""
        hostID = try c.decodeIfPresent(String.self, forKey: .hostID) ?? ""
        endpointID = try c.decodeIfPresent(String.self, forKey: .endpointID) ?? ""
        deviceCode = try c.decodeIfPresent(String.self, forKey: .deviceCode) ?? ""
        deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? ""
        deviceRole = try c.decodeIfPresent(String.self, forKey: .deviceRole) ?? ""
        lanHint = try c.decodeIfPresent(String.self, forKey: .lanHint) ?? ""
        tailscaleIP = try c.decodeIfPresent(String.self, forKey: .tailscaleIP) ?? ""
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        quotaState = try c.decodeIfPresent(String.self, forKey: .quotaState) ?? "active"
        lastSeenMs = try c.decodeIfPresent(Int64.self, forKey: .lastSeenMs) ?? 0
    }
}

public struct BoundHostQuotaConflictItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { hostID }
    public let hostID: String
    public let hostDeviceID: String
    public let displayName: String
    public let platform: String
    public let online: Bool
    public let quotaState: String

    public init(
        hostID: String,
        hostDeviceID: String = "",
        displayName: String,
        platform: String,
        online: Bool = false,
        quotaState: String = "active"
    ) {
        self.hostID = hostID
        self.hostDeviceID = hostDeviceID
        self.displayName = displayName
        self.platform = platform
        self.online = online
        self.quotaState = quotaState
    }

    enum CodingKeys: String, CodingKey {
        case hostID = "host_id"
        case hostDeviceID = "host_device_id"
        case displayName = "display_name"
        case platform
        case online
        case quotaState = "quota_state"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hostID = try c.decodeIfPresent(String.self, forKey: .hostID) ?? ""
        hostDeviceID = try c.decodeIfPresent(String.self, forKey: .hostDeviceID) ?? ""
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? "Tally Host"
        platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? "macos"
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        quotaState = try c.decodeIfPresent(String.self, forKey: .quotaState) ?? "active"
    }
}

public struct HostQuotaExceededInfo: Sendable, Equatable, Identifiable {
    public let id = UUID()
    public let maxBoundHosts: Int
    public let activeCount: Int
    public let planID: String
    public let activeHosts: [BoundHostQuotaConflictItem]

    public init(
        maxBoundHosts: Int,
        activeCount: Int,
        planID: String,
        activeHosts: [BoundHostQuotaConflictItem]
    ) {
        self.maxBoundHosts = maxBoundHosts
        self.activeCount = activeCount
        self.planID = planID
        self.activeHosts = activeHosts
    }
}

public struct CloudAuthSessionResponse: Codable, Sendable, Equatable {
    public let accessToken: String
    public let expiresIn: Int
    public let refreshToken: String
    public let user: CloudUserProfile
    public let entitlement: SignedEntitlementEnvelope
    public let relayToken: RelayTokenResponse?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case user
        case entitlement
        case relayToken = "relay_token"
    }
}

public struct CloudRedeemRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(code)-\(redeemedAtMs)" }
    public let code: String
    public let rewardKind: String
    public let rewardLabel: String
    public let addedDays: Int
    public let addedAICredits: Int
    public let addedSTTMinutes: Int
    public let redeemedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case code
        case rewardKind = "reward_kind"
        case rewardLabel = "reward_label"
        case addedDays = "added_days"
        case addedAICredits = "added_ai_credits"
        case addedSTTMinutes = "added_stt_minutes"
        case redeemedAtMs = "redeemed_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        rewardKind = try c.decodeIfPresent(String.self, forKey: .rewardKind) ?? "pro_duration"
        rewardLabel = try c.decodeIfPresent(String.self, forKey: .rewardLabel) ?? ""
        addedDays = try c.decodeIfPresent(Int.self, forKey: .addedDays) ?? 0
        addedAICredits = try c.decodeIfPresent(Int.self, forKey: .addedAICredits) ?? 0
        addedSTTMinutes = try c.decodeIfPresent(Int.self, forKey: .addedSTTMinutes) ?? 0
        redeemedAtMs = try c.decodeIfPresent(Int64.self, forKey: .redeemedAtMs) ?? 0
    }
}

public struct RedeemCodeResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let code: String
    public let rewardKind: String
    public let rewardLabel: String
    public let addedDays: Int
    public let addedAICredits: Int
    public let addedSTTMinutes: Int
    public let entitlement: SignedEntitlementEnvelope
    public let relayToken: RelayTokenResponse?

    public init(
        ok: Bool,
        code: String,
        rewardKind: String = "pro_duration",
        rewardLabel: String = "",
        addedDays: Int = 0,
        addedAICredits: Int = 0,
        addedSTTMinutes: Int = 0,
        entitlement: SignedEntitlementEnvelope,
        relayToken: RelayTokenResponse? = nil
    ) {
        self.ok = ok
        self.code = code
        self.rewardKind = rewardKind
        self.rewardLabel = rewardLabel
        self.addedDays = addedDays
        self.addedAICredits = addedAICredits
        self.addedSTTMinutes = addedSTTMinutes
        self.entitlement = entitlement
        self.relayToken = relayToken
    }

    enum CodingKeys: String, CodingKey {
        case ok
        case code
        case rewardKind = "reward_kind"
        case rewardLabel = "reward_label"
        case addedDays = "added_days"
        case addedAICredits = "added_ai_credits"
        case addedSTTMinutes = "added_stt_minutes"
        case entitlement
        case relayToken = "relay_token"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        rewardKind = try c.decodeIfPresent(String.self, forKey: .rewardKind) ?? "pro_duration"
        rewardLabel = try c.decodeIfPresent(String.self, forKey: .rewardLabel) ?? ""
        addedDays = try c.decodeIfPresent(Int.self, forKey: .addedDays) ?? 0
        addedAICredits = try c.decodeIfPresent(Int.self, forKey: .addedAICredits) ?? 0
        addedSTTMinutes = try c.decodeIfPresent(Int.self, forKey: .addedSTTMinutes) ?? 0
        entitlement = try c.decode(SignedEntitlementEnvelope.self, forKey: .entitlement)
        relayToken = try c.decodeIfPresent(RelayTokenResponse.self, forKey: .relayToken)
    }
}

public struct AgentVoiceReplyPayload: Codable, Sendable, Equatable {
    public let requestID: String?
    public let sessionID: String
    public let agent: String
    public let text: String
    public let submit: Bool
    public let source: String

    public init(requestID: String? = nil, sessionID: String, agent: String = "", text: String, submit: Bool = true, source: String = "voice_draft") {
        self.requestID = requestID
        self.sessionID = sessionID
        self.agent = agent
        self.text = text
        self.submit = submit
        self.source = source
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case sessionID = "session_id"
        case agent
        case text
        case submit
        case source
    }
}

public struct LiveQATeleprompterEvent: Codable, Sendable, Equatable {
    public let mode: String
    public let active: Bool
    public let question: String
    public let answerMarkdown: String
    public let isStreaming: Bool
    public let citedSources: [String]
    public let elapsedSeconds: Int
    public let updatedAtMs: Int64

    public init(
        mode: String,
        active: Bool,
        question: String = "",
        answerMarkdown: String = "",
        isStreaming: Bool = false,
        citedSources: [String] = [],
        elapsedSeconds: Int = 0,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.mode = mode
        self.active = active
        self.question = question
        self.answerMarkdown = answerMarkdown
        self.isStreaming = isStreaming
        self.citedSources = citedSources
        self.elapsedSeconds = elapsedSeconds
        self.updatedAtMs = updatedAtMs
    }

    enum CodingKeys: String, CodingKey {
        case mode
        case active
        case question
        case answerMarkdown = "answer_markdown"
        case isStreaming = "is_streaming"
        case citedSources = "cited_sources"
        case elapsedSeconds = "elapsed_seconds"
        case updatedAtMs = "updated_at_ms"
    }
}

public struct DesktopRedemptionPortalPlanHint: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(title)-\(durationDays)-\(url)" }
    public let title: String
    public let priceText: String
    public let durationDays: Int
    public let url: String

    enum CodingKeys: String, CodingKey {
        case title
        case priceText = "price_text"
        case durationDays = "duration_days"
        case url
    }

    public init(title: String = "", priceText: String = "", durationDays: Int = 30, url: String = "") {
        self.title = title
        self.priceText = priceText
        self.durationDays = durationDays
        self.url = url
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        priceText = try c.decodeIfPresent(String.self, forKey: .priceText) ?? ""
        durationDays = try c.decodeIfPresent(Int.self, forKey: .durationDays) ?? 30
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
    }
}

public struct DesktopRedemptionPortalConfig: Codable, Sendable, Equatable {
    public let enabled: Bool
    public let purchaseURL: String
    public let buttonLabel: String
    public let guideText: String
    public let planHints: [DesktopRedemptionPortalPlanHint]

    enum CodingKeys: String, CodingKey {
        case enabled
        case purchaseURL = "purchase_url"
        case buttonLabel = "button_label"
        case guideText = "guide_text"
        case planHints = "plan_hints"
    }

    public init(
        enabled: Bool = false,
        purchaseURL: String = "",
        buttonLabel: String = "前往购买卡密",
        guideText: String = "在发卡页下单付款后复制 Pro 兑换码，返回此处粘贴即可秒级激活 Pro。",
        planHints: [DesktopRedemptionPortalPlanHint] = []
    ) {
        self.enabled = enabled
        self.purchaseURL = purchaseURL
        self.buttonLabel = buttonLabel
        self.guideText = guideText
        self.planHints = planHints
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        purchaseURL = (try c.decodeIfPresent(String.self, forKey: .purchaseURL) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawLabel = (try c.decodeIfPresent(String.self, forKey: .buttonLabel) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        buttonLabel = rawLabel.isEmpty ? "前往购买卡密" : rawLabel
        let rawGuide = (try c.decodeIfPresent(String.self, forKey: .guideText) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guideText = rawGuide.isEmpty ? "在发卡页下单付款后复制 Pro 兑换码，返回此处粘贴即可秒级激活 Pro。" : rawGuide
        planHints = try c.decodeIfPresent([DesktopRedemptionPortalPlanHint].self, forKey: .planHints) ?? []
    }

    public var isActive: Bool {
        enabled && Self.isSafeExternalURL(purchaseURL)
    }

    public static func isSafeExternalURL(_ raw: String) -> Bool {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return false
        }
        let lower = clean.lowercased()
        return lower.hasPrefix("https://")
            || lower.hasPrefix("http://127.0.0.1")
            || lower.hasPrefix("http://localhost")
    }
}

public enum RedeemCodeNormalizer {
    private static let canonicalPattern = try! NSRegularExpression(
        pattern: #"TALLY-PRO-[A-Z2-9]{4}(?:-[A-Z2-9]{4}){4}"#,
        options: []
    )
    private static let compactPattern = try! NSRegularExpression(
        pattern: #"TALLYPRO([A-Z2-9]{20})"#,
        options: []
    )

    public static func normalize(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !upper.isEmpty else { return "" }
        let fullRange = NSRange(upper.startIndex..<upper.endIndex, in: upper)
        if let match = canonicalPattern.firstMatch(in: upper, options: [], range: fullRange),
           let range = Range(match.range, in: upper) {
            return String(upper[range])
        }
        let collapsed = upper
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_")))
            .joined()
        let collapsedRange = NSRange(collapsed.startIndex..<collapsed.endIndex, in: collapsed)
        if let match = compactPattern.firstMatch(in: collapsed, options: [], range: collapsedRange),
           let payloadRange = Range(match.range(at: 1), in: collapsed) {
            let payload = String(collapsed[payloadRange])
            var groups: [String] = []
            var idx = payload.startIndex
            while idx < payload.endIndex {
                let next = payload.index(idx, offsetBy: 4, limitedBy: payload.endIndex) ?? payload.endIndex
                groups.append(String(payload[idx..<next]))
                idx = next
            }
            return "TALLY-PRO-" + groups.joined(separator: "-")
        }
        return upper.components(separatedBy: .whitespacesAndNewlines).joined()
    }
}

public struct EntitlementRelayCap: Equatable, Sendable {
    public let profile: RelayProfileKind
    public let maxBitrateBps: Int
    public let maxFPS: Int
    public let maxLongEdge: Int

    public init(profile: RelayProfileKind, maxBitrateBps: Int, maxFPS: Int, maxLongEdge: Int) {
        self.profile = profile
        self.maxBitrateBps = maxBitrateBps
        self.maxFPS = maxFPS
        self.maxLongEdge = maxLongEdge
    }

    public static let economy = EntitlementRelayCap(
        profile: .economy,
        maxBitrateBps: 1_500_000,
        maxFPS: 20,
        maxLongEdge: 1600
    )

    public static let pro = EntitlementRelayCap(
        profile: .pro,
        maxBitrateBps: 6_000_000,
        maxFPS: 60,
        maxLongEdge: 2560
    )

    public static func from(limits: EntitlementLimits) -> EntitlementRelayCap {
        EntitlementRelayCap(
            profile: limits.relayProfile,
            maxBitrateBps: limits.relayMaxBitrateBps,
            maxFPS: limits.relayMaxFPS,
            maxLongEdge: limits.relayMaxLongEdge
        )
    }
}
