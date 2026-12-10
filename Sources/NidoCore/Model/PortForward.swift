// SPDX-License-Identifier: Apache-2.0

/// A TCP port of the guest the Mac reaches on its loopback: `127.0.0.1:<hostPort>` goes to the
/// guest's `guestPort` through `gvproxy` (controlled network only). Never on another address of
/// the Mac. The controlled network lets through only the connections the Mac opens to a forwarded
/// port, and their replies (`EgressFilter`); it opens no domain.
public struct PortForward: Codable, Sendable, Hashable {
    public let hostPort: UInt16
    public let guestPort: UInt16

    /// The lowest Mac port: below it ports are privileged, and well-known services live there.
    public static let lowestHostPort: UInt16 = 1024
    /// Most forwards a VM may have: each one is a listening socket of `gvproxy`.
    public static let maxCount = 16

    public init(hostPort: UInt16, guestPort: UInt16) {
        self.hostPort = hostPort
        self.guestPort = guestPort
    }

    /// One entry of a stored list: nil when it does not decode, so a bad entry never takes the
    /// others with it (`VMConfig`).
    struct Lenient: Decodable {
        let value: PortForward?

        init(from decoder: any Decoder) throws {
            value = try? PortForward(from: decoder)
        }
    }

    /// Accepts `forwards` when every Mac port is at least `lowestHostPort` and appears once, every
    /// guest port is not 0, and there are at most `maxCount`. Throws `.invalidPortForward` with the
    /// first problem, localized.
    public static func validate(_ forwards: [PortForward]) throws(NidoError) {
        guard forwards.count <= maxCount else {
            throw .invalidPortForward(L10n.string("at most \(String(maxCount)) port forwards per VM"))
        }
        var seen: Set<UInt16> = []
        for forward in forwards {
            guard forward.hostPort >= lowestHostPort else {
                throw .invalidPortForward(L10n.string("the Mac port \(String(forward.hostPort)) is below 1024"))
            }
            guard forward.guestPort != 0 else {
                throw .invalidPortForward(L10n.string("the guest port must be between 1 and 65535"))
            }
            guard seen.insert(forward.hostPort).inserted else {
                throw .invalidPortForward(L10n.string("the Mac port \(String(forward.hostPort)) is forwarded twice"))
            }
        }
    }

    /// A port number written with 1 to 5 ASCII digits, at most 65535; nil otherwise (no sign, no
    /// spaces, no other digits). 0 passes: `validate` names it.
    public static func port(_ text: some StringProtocol) -> UInt16? {
        guard (1...5).contains(text.utf8.count), text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return UInt16(text)
    }

    /// The forward from the two ports as typed (Settings › Network); `.invalidPortForward` when
    /// either is not a port (`port`). The list is still checked with `validate`.
    public static func parse(hostPort: String, guestPort: String) throws(NidoError) -> PortForward {
        guard let host = port(hostPort), let guest = port(guestPort) else {
            throw .invalidPortForward(L10n.string("write each port as a number from 1 to 65535"))
        }
        return PortForward(hostPort: host, guestPort: guest)
    }
}
