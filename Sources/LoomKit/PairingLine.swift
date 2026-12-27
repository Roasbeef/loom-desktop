import Foundation

/// The line `loomd pair` prints, `wss://box.ts.net:8443#<owner token>`: an address and the
/// credential for it, pasted as one.
public struct PairingLine: Sendable, Equatable {
    public let address: String
    public let token: String

    /// Reads a pairing line, or nil for anything else, such as an address on its own.
    public init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "#", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let address = String(parts[0])
        let token = String(parts[1])
        guard
            address.hasPrefix("wss://") || address.hasPrefix("ws://"),
            DaemonDiscovery.isOwnerToken(token)
        else { return nil }
        self.address = address
        self.token = token
    }
}
