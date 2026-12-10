// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCore

/// The host-only network (#24): one isolated vmnet network per VM, `10.98.N.0/24`, the Mac at
/// `.1` and the VM at `.2`; the config key, the allocation, the refusals, the guest's side.
@Suite struct HostOnlyNetworkTests {
    private struct Root {
        let paths: NidoPaths
        init() throws {
            paths = NidoPaths(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("nido-hostonly-\(UUID().uuidString)", isDirectory: true))
            try paths.ensureRoot()
        }
        func cleanup() { try? FileManager.default.removeItem(at: paths.root) }

        @discardableResult
        func makeVM(_ name: String, guest: GuestOS = .linux, link: HostOnlyLink? = nil) throws -> VMBundle {
            var config = VMConfig(
                id: UUID(), name: try VMName(name), guest: guest, cpuCount: 2, memoryBytes: 2 << 30,
                diskBytes: 8 << 30, macAddress: "02:00:00:00:00:01", distribution: .debian13)
            config.hostOnly = link
            return try VMBundle.create(config: config, paths: paths)
        }
    }

    @Test func addressesFollowTheSubnet() throws {
        let link = try #require(HostOnlyLink(subnet: 7, macAddress: "02:AA:bb:cc:dd:ee", network: UUID()))
        #expect(link.macSideAddress == "10.98.7.1")
        #expect(link.guestAddress == "10.98.7.2")
        #expect(link.macAddress == "02:aa:bb:cc:dd:ee")
        #expect(HostOnlyLink(subnet: 0, macAddress: "02:00:00:00:00:01", network: UUID()) == nil)
        #expect(HostOnlyLink(subnet: 255, macAddress: "02:00:00:00:00:01", network: UUID()) == nil)
        #expect(HostOnlyLink(subnet: 1, macAddress: "01:00:00:00:00:01", network: UUID()) == nil)
    }

    /// Off by default and not written; written when set; a value that does not decode reads as
    /// none. It changes the machine: in `stateHash()` only when set.
    @Test func configKeyAndStateHash() throws {
        var config = VMConfig(
            id: UUID(), name: try VMName("web"), guest: .linux, cpuCount: 2, memoryBytes: 2 << 30,
            diskBytes: 8 << 30, macAddress: "02:00:00:00:00:01")
        let plainHash = config.stateHash()
        #expect(!String(decoding: try config.encoded(), as: UTF8.self).contains("hostOnly"))
        config.hostOnly = HostOnlyLink(subnet: 3, macAddress: "02:00:00:00:00:03", network: UUID())
        let decoded = try JSONDecoder().decode(VMConfig.self, from: try config.encoded())
        #expect(decoded.hostOnly == config.hostOnly)
        #expect(config.stateHash() != plainHash)

        var json = try JSONSerialization.jsonObject(with: try config.encoded()) as! [String: Any]
        json["hostOnly"] = ["subnet": 999, "macAddress": "x", "network": "nope"]
        let broken = try JSONDecoder().decode(VMConfig.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(broken.hostOnly == nil)
    }

    /// Joining gives the lowest subnet no other VM of the root has, a new MAC and a new network;
    /// a VM already on keeps its place; leaving clears it.
    @Test func joiningAllocatesTheLowestFreeSubnet() throws {
        let root = try Root()
        defer { root.cleanup() }
        try root.makeVM("a", link: HostOnlyLink(subnet: 1, macAddress: "02:00:00:00:01:01", network: UUID()))
        let b = try root.makeVM("b")
        var config = try b.readConfig()
        try HostOnlyNetwork.join(&config, bundle: b, paths: root.paths)
        let link = try #require(config.hostOnly)
        #expect(link.subnet == 2)
        #expect(PrivateNetwork.normalizedMAC(link.macAddress) != nil)
        let again = link
        try HostOnlyNetwork.join(&config, bundle: b, paths: root.paths)
        #expect(config.hostOnly == again)
        HostOnlyNetwork.leave(&config)
        #expect(config.hostOnly == nil)
    }

    @Test func macAndSuspendedVMsAreRefused() throws {
        let root = try Root()
        defer { root.cleanup() }
        let mac = try root.makeVM("mac", guest: .macos)
        var macConfig = try mac.readConfig()
        #expect(throws: NidoError.hostOnlyNotForMac("mac")) {
            try HostOnlyNetwork.join(&macConfig, bundle: mac, paths: root.paths)
        }
        let vm = try root.makeVM("vm")
        try Data("saved".utf8).write(to: vm.stateURL)
        var config = try vm.updateConfig { $0.suspendedConfigHash = $0.stateHash() }
        #expect(throws: NidoError.hostOnlySuspended("vm")) {
            try HostOnlyNetwork.join(&config, bundle: vm, paths: root.paths)
        }
    }

    private static func ipv4(source: [UInt8], destination: [UInt8]) -> [UInt8] {
        var header = [UInt8](repeating: 0, count: 20)
        header[0] = 0x45
        header.replaceSubrange(12..<16, with: source)
        header.replaceSubrange(16..<20, with: destination)
        return [UInt8](repeating: 0xaa, count: 6) + [0x02, 0, 0, 0, 0, 1] + [0x08, 0x00] + header
    }

    /// The Mac forwards IP when Apple's NAT runs: the relay, not the Mac's routing, keeps the VM
    /// to the Mac's address. Out: only ARP and IPv4 to `.1`; in: only ARP and IPv4 from `.1`.
    @Test func onlyTheMacSideAddressPasses() throws {
        let mac: [UInt8] = [10, 98, 4, 1]
        let vm: [UInt8] = [10, 98, 4, 2]
        let arp = [UInt8](repeating: 0xff, count: 6) + [0x02, 0, 0, 0, 0, 1] + [0x08, 0x06] + [UInt8](repeating: 0, count: 28)
        let ipv6 = [UInt8](repeating: 0xaa, count: 6) + [0x02, 0, 0, 0, 0, 1] + [0x86, 0xdd] + [UInt8](repeating: 0, count: 40)
        func out(_ frame: [UInt8]) -> Bool { frame.withUnsafeBytes { PrivateNetworkRelay.hostOnlyAllows($0, peer: mac, outbound: true) } }
        func into(_ frame: [UInt8]) -> Bool { frame.withUnsafeBytes { PrivateNetworkRelay.hostOnlyAllows($0, peer: mac, outbound: false) } }

        #expect(out(arp) && into(arp))
        #expect(out(Self.ipv4(source: vm, destination: mac)))
        #expect(!out(Self.ipv4(source: vm, destination: [192, 168, 64, 5])))
        #expect(!out(Self.ipv4(source: vm, destination: [10, 98, 5, 2])))
        #expect(into(Self.ipv4(source: mac, destination: vm)))
        #expect(!into(Self.ipv4(source: [10, 98, 5, 2], destination: vm)))
        #expect(!out(ipv6) && !into(ipv6))
        #expect(!out(Array(Self.ipv4(source: vm, destination: mac).prefix(30))))
    }

    /// The guest's card gets `10.98.N.2/24`, no gateway, matched by MAC.
    @Test func guestCommandGivesTheCardItsAddress() throws {
        let link = try #require(HostOnlyLink(subnet: 4, macAddress: "02:00:00:00:00:04", network: UUID()))
        let debian = try #require(HostOnlyNetwork.guestCommand(link, distribution: .debian13))
        #expect(debian.contains("MACAddress=02:00:00:00:00:04") && debian.contains("Address=10.98.4.2/24"))
        #expect(!debian.contains("Gateway"))
        let fedora = try #require(HostOnlyNetwork.guestCommand(link, distribution: .fedora45))
        #expect(fedora.contains("ipv4.addresses 10.98.4.2/24") && fedora.contains("02:00:00:00:00:04"))
        #expect(HostOnlyNetwork.guestCommand(link, distribution: nil) == nil)
    }
}
