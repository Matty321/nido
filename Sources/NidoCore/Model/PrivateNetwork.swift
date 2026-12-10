// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A Linux VM's place on Nido's private network (#12, `VMConfig.privateNetwork`): the address
/// Nido gave it on `PrivateNetwork.subnet` and the MAC of the second network card that joins it.
/// Nothing else: the network has no gateway, no DNS and no DHCP, so the guest reaches only the
/// other VMs on it, never the internet or the Mac.
public struct PrivateNetworkMember: Codable, Equatable, Sendable {
    /// Dotted IPv4, one of `PrivateNetwork.hostAddresses`.
    public let address: String
    /// Lowercase, a locally administered unicast address.
    public let macAddress: String

    /// Nil when `address` is not a host of the private subnet or `macAddress` is not a locally
    /// administered unicast MAC (lowercased here).
    public init?(address: String, macAddress: String) {
        guard let host = PrivateNetwork.host(of: address), let mac = PrivateNetwork.normalizedMAC(macAddress) else {
            return nil
        }
        self.address = PrivateNetwork.address(host)
        self.macAddress = mac
    }

    private enum CodingKeys: String, CodingKey { case address, macAddress }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let member = PrivateNetworkMember(
            address: try c.decode(String.self, forKey: .address), macAddress: try c.decode(String.self, forKey: .macAddress))
        else {
            throw DecodingError.dataCorruptedError(forKey: .address, in: c, debugDescription: "not a private network member")
        }
        self = member
    }

    /// The host part of `address` (1...254).
    public var host: Int { PrivateNetwork.host(of: address) ?? 0 }
}

/// Nido's one private network: `10.97.0.0/24`, its hosts `.1` to `.254`, no gateway.
public enum PrivateNetwork {
    public static let prefixLength = 24
    public static let subnet = "10.97.0.0/24"
    public static let hostAddresses = 1...254

    /// `10.97.0.<host>`.
    public static func address(_ host: Int) -> String { "10.97.0.\(host)" }

    /// The host part of a dotted address on the subnet (1...254), nil otherwise.
    public static func host(of address: String) -> Int? {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "10", parts[1] == "97", parts[2] == "0",
            parts[3].allSatisfy(\.isASCII), parts[3].allSatisfy(\.isNumber), parts[3].count <= 3,
            let host = Int(parts[3]), hostAddresses.contains(host), String(host) == parts[3]
        else { return nil }
        return host
    }

    /// `mac` lowercased when it is six hex octets of a locally administered unicast address.
    public static func normalizedMAC(_ mac: String) -> String? {
        let parts = mac.lowercased().split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) && $0.allSatisfy(\.isASCII) }),
            let first = UInt8(parts[0], radix: 16), first & 0x02 != 0, first & 0x01 == 0
        else { return nil }
        return parts.joined(separator: ":")
    }
}

// MARK: - Identifier, joining, the guest's side

extension PrivateNetwork {
    /// The file in the Nido root that holds the network's identifier (a UUID, 0600).
    public static let identifierFileName = "private-network.id"

    /// The identifier vmnet groups the private network's interfaces by
    /// (`vmnet_network_identifier_key`): random, one per Nido root, made on first use and then
    /// kept. Only a process that knows it can join: it never leaves the root. A symlink, FIFO or
    /// foreign file in its place is refused (`NidoError.unsafePath`).
    public static func identifier(paths: NidoPaths) throws -> UUID {
        let url = paths.root.appendingPathComponent(identifierFileName)
        if let existing = try read(url) { return existing }
        // Made beside it, then linked in: of two processes making it at once, one wins and both
        // read what won.
        let temporary = paths.root.appendingPathComponent(".\(identifierFileName).\(UUID().uuidString).tmp")
        try PrivateFile.writeAtomically(Data(UUID().uuidString.utf8), to: temporary)
        let linked = link(temporary.path, url.path) == 0 ? 0 : errno
        // At once: until then the file has two names, which `PrivateFile` refuses.
        _ = unlink(temporary.path)
        if linked != 0, linked != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: linked) ?? .EIO) }
        guard let made = try read(url) else { throw NidoError.unsafePath(identifierFileName) }
        return made
    }

    private static func read(_ url: URL) throws -> UUID? {
        let fd: Int32
        do {
            fd = try PrivateFile.open(url, flags: O_RDONLY, label: identifierFileName)
        } catch let error as POSIXError where error.code == .ENOENT {
            return nil
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let data = try handle.read(upToCount: 64) ?? Data()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = UUID(uuidString: text) else { throw NidoError.unsafePath(identifierFileName) }
        return id
    }

    /// Runs `body` while no other Nido process gives out an address (`flock` on a lock file in
    /// the root): wrap the whole edit that joins, so two VMs never get the same address.
    public static func withAllocationLock<T>(paths: NidoPaths, _ body: () throws -> T) throws -> T {
        let url = paths.root.appendingPathComponent(".private-network.lock")
        let fd = try PrivateFile.open(url, flags: O_RDWR | O_CREAT, label: url.lastPathComponent)
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    /// Puts `config` (a Linux VM, stopped, not suspended: the caller holds its lock) on the
    /// private network: the lowest address no other VM of the root has, and a new MAC for its
    /// second card. A VM already on it keeps its place.
    public static func join(
        _ config: inout VMConfig, bundle: VMBundle, paths: NidoPaths,
        newMAC: () -> String = { randomMAC() }
    ) throws {
        guard config.guest == .linux else { throw NidoError.privateNetworkNotForMac(config.name.rawValue) }
        try checkNotSuspended(bundle, config)
        if config.privateNetwork != nil { return }
        config.privateNetwork = try allocate(paths: paths, excluding: config.id, newMAC: newMAC)
    }

    /// The lowest free address and a new MAC, for a VM (`excluding`) not on the network yet.
    public static func allocate(
        paths: NidoPaths, excluding id: UUID, newMAC: () -> String = { randomMAC() }
    ) throws -> PrivateNetworkMember {
        let taken = Set(((try? VMBundle.list(paths: paths)) ?? []).compactMap { bundle -> Int? in
            guard let other = try? bundle.readConfig(), other.id != id else { return nil }
            return other.privateNetwork?.host
        })
        guard let host = hostAddresses.first(where: { !taken.contains($0) }),
            let member = PrivateNetworkMember(address: address(host), macAddress: newMAC())
        else { throw NidoError.privateNetworkFull }
        return member
    }

    /// Takes `config` off the private network.
    public static func leave(_ config: inout VMConfig) {
        config.privateNetwork = nil
    }

    /// A suspended VM can't gain or lose a card: its saved state has the machine it had.
    public static func checkNotSuspended(_ bundle: VMBundle, _ config: VMConfig) throws(NidoError) {
        if bundle.hasSuspendedState(config) { throw .privateNetworkSuspended(config.name.rawValue) }
    }

    /// A locally administered unicast MAC, random.
    public static func randomMAC() -> String {
        var bytes = (0..<6).map { _ in UInt8.random(in: 0...255) }
        bytes[0] = (bytes[0] & 0xfc) | 0x02
        return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    /// What to run once in the guest so the card with `member`'s MAC gets its address, matched by
    /// MAC and kept across restarts: a systemd-networkd file (Debian, Ubuntu) or a NetworkManager
    /// connection (Fedora). Nil for a VM of no known distribution (made from an ISO).
    public static func guestCommand(_ member: PrivateNetworkMember, distribution: LinuxDistribution?) -> String? {
        let cidr = "\(member.address)/\(prefixLength)"
        switch distribution {
        case .debian13, .ubuntu2604, .ubuntu2404:
            return "printf '[Match]\\nMACAddress=\(member.macAddress)\\n\\n[Network]\\nAddress=\(cidr)\\n' | sudo tee /etc/systemd/network/60-nido-private.network > /dev/null && sudo networkctl reload"
        case .fedora45:
            return "sudo nmcli connection add type ethernet con-name nido-private ifname '*' 802-3-ethernet.mac-address \(member.macAddress) ipv4.method manual ipv4.addresses \(cidr) ipv6.method link-local"
        case nil:
            return nil
        }
    }
}
