import Foundation

public struct KeepAwakePolicyDecision: Sendable, Equatable {
    public let preventSystemSleep: Bool
    public let preventDisplaySleep: Bool
    public let reason: String

    public init(preventSystemSleep: Bool, preventDisplaySleep: Bool, reason: String) {
        self.preventSystemSleep = preventSystemSleep
        self.preventDisplaySleep = preventDisplaySleep
        self.reason = reason
    }

    /// Separates system sleep prevention (allows screen off while keeping Wi-Fi & remote host reachable
    /// on AC power) from display sleep prevention (keeps screen lit when explicitly requested or under curtain).
    public static func resolve(
        manualKeepAwake: Bool,
        privacyCurtainActive: Bool,
        remoteHostRunning: Bool,
        onACPower: Bool
    ) -> KeepAwakePolicyDecision {
        if manualKeepAwake {
            return KeepAwakePolicyDecision(
                preventSystemSleep: true,
                preventDisplaySleep: true,
                reason: "Tally Agent Manual Keep Awake"
            )
        }
        if privacyCurtainActive {
            return KeepAwakePolicyDecision(
                preventSystemSleep: true,
                preventDisplaySleep: true,
                reason: "Tally Agent Privacy Curtain"
            )
        }
        if remoteHostRunning && onACPower {
            return KeepAwakePolicyDecision(
                preventSystemSleep: true,
                preventDisplaySleep: false,
                reason: "Tally Agent Remote Standby (AC Power)"
            )
        }
        return KeepAwakePolicyDecision(
            preventSystemSleep: false,
            preventDisplaySleep: false,
            reason: "idle"
        )
    }
}
