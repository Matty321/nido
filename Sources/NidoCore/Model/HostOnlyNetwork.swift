// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A Linux VM's place on its host-only network (#24, `VMConfig.hostOnly`): a card with
/// `macAddress` on an isolated vmnet network of its own (`network`), `10.98.<subnet>.0/24`, where
/// the Mac has `.1` and the VM `.2`. Nothing else is on it: no other VM, no gateway, no DNS.
public struct HostOnlyLink: Codable, Equatable, Sendable {
    /// The third octet, 1...254: one per VM of the root.
    public let subnet: Int
    /// Lowercase, a locally administered unicast address.
    public let macAddress: String
    /// The vmnet network identifier (`vmnet_network_identifier_key`): random, this VM's own.
    public let network: UUID

    /// Nil when `subnet` is out of range or `macAddress` is not a locally administered unicast MAC.
    public init?(subnet: Int, macAddress: String, network: UUID) {
        guard HostOnlyNetwork.subnets.contains(subnet), let mac = PrivateNetwork.normalizedMAC(macAddress) else {
            return nil
        }
        self.subnet = subnet
        self.macAddress = mac
        self.network = network
    }

    private enum CodingKeys: String, CodingKey { case subnet, macAddress, network }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let link = HostOnlyLink(
            subnet: try c.decode(Int.self, forKey: .subnet), macAddress: try c.decode(String.self, forKey: .macAddress),
            network: try c.decode(UUID.self, forKey: .network))
        else {
            throw DecodingError.dataCorruptedError(forKey: .subnet, in: c, debugDescription: "not a host-only link")
        }
        self = link
    }

    /// The Mac's address on the network: `10.98.<subnet>.1`.
    public var macSideAddress: String { "10.98.\(subnet).1" }
    /// The VM's address: `10.98.<subnet>.2`.
    public var guestAddress: String { "10.98.\(subnet).2" }
}

/// Host-only networks (#24): one per VM that asks for one, so the Mac reaches a service in it
/// without a port forward. The VM reaches the Mac's address on that network only: vmnet host mode
/// has no NAT and no route out.
public enum HostOnlyNetwork {
    public static let prefixLength = 24
    public static let subnetMask = "255.255.255.0"
    public static let subnets = 1...254

    /// Puts `config` (a Linux VM, stopped, not suspended: the caller holds its lock and the
    /// root's allocation lock) on a host-only network of its own: the lowest subnet no other VM
    /// of the root has, a new MAC and a new network identifier. A VM already on keeps its link.
    public static func join(
        _ config: inout VMConfig, bundle: VMBundle, paths: NidoPaths,
        newMAC: () -> String = { PrivateNetwork.randomMAC() }
    ) throws {
        guard config.guest == .linux else { throw NidoError.hostOnlyNotForMac(config.name.rawValue) }
        try checkNotSuspended(bundle, config)
        if config.hostOnly != nil { return }
        let taken = Set(((try? VMBundle.list(paths: paths)) ?? []).compactMap { other -> Int? in
            guard let otherConfig = try? other.readConfig(), otherConfig.id != config.id else { return nil }
            return otherConfig.hostOnly?.subnet
        })
        guard let subnet = subnets.first(where: { !taken.contains($0) }),
            let link = HostOnlyLink(subnet: subnet, macAddress: newMAC(), network: UUID())
        else { throw NidoError.hostOnlyFull }
        config.hostOnly = link
    }

    /// Takes `config` off its host-only network.
    public static func leave(_ config: inout VMConfig) {
        config.hostOnly = nil
    }

    /// A suspended VM can't gain or lose a card: its saved state has the machine it had.
    public static func checkNotSuspended(_ bundle: VMBundle, _ config: VMConfig) throws(NidoError) {
        if bundle.hasSuspendedState(config) { throw .hostOnlySuspended(config.name.rawValue) }
    }

    /// What to run once in the guest so the card with `link`'s MAC gets `10.98.N.2/24`, no
    /// gateway, kept across restarts. Nil for a VM of no known distribution (made from an ISO).
    public static func guestCommand(_ link: HostOnlyLink, distribution: LinuxDistribution?) -> String? {
        let cidr = "\(link.guestAddress)/\(prefixLength)"
        switch distribution {
        case .debian13, .ubuntu2604, .ubuntu2404:
            return "printf '[Match]\\nMACAddress=\(link.macAddress)\\n\\n[Network]\\nAddress=\(cidr)\\n' | sudo tee /etc/systemd/network/61-nido-host-only.network > /dev/null && sudo networkctl reload"
        case .fedora45:
            return "sudo nmcli connection add type ethernet con-name nido-host-only ifname '*' 802-3-ethernet.mac-address \(link.macAddress) ipv4.method manual ipv4.addresses \(cidr) ipv6.method link-local"
        case nil:
            return nil
        }
    }
}
