// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCore

/// Nido's private network (#12): its identifier, addresses, joining and leaving, and the
/// guest's side.
@Suite struct PrivateNetworkTests {
    private struct Root {
        let paths: NidoPaths
        init() throws {
            paths = NidoPaths(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("nido-private-\(UUID().uuidString)", isDirectory: true))
            try paths.ensureRoot()
        }
        func cleanup() { try? FileManager.default.removeItem(at: paths.root) }

        @discardableResult
        func makeVM(_ name: String, guest: GuestOS = .linux, member: PrivateNetworkMember? = nil,
                    distribution: LinuxDistribution? = .debian13) throws -> VMBundle {
            var config = VMConfig(
                id: UUID(), name: try VMName(name), guest: guest, cpuCount: 2, memoryBytes: 2 << 30,
                diskBytes: 8 << 30, macAddress: "02:00:00:00:00:01", distribution: distribution)
            config.privateNetwork = member
            return try VMBundle.create(config: config, paths: paths)
        }
    }

    private static func member(_ host: Int) -> PrivateNetworkMember {
        PrivateNetworkMember(address: PrivateNetwork.address(host), macAddress: String(format: "02:6e:69:64:6f:%02x", host))!
    }

    /// One identifier per Nido root: made once (0600), then always the same.
    @Test func identifierIsMadeOnceAndKept() throws {
        let root = try Root()
        defer { root.cleanup() }
        let first = try PrivateNetwork.identifier(paths: root.paths)
        #expect(try PrivateNetwork.identifier(paths: root.paths) == first)
        let url = root.paths.root.appendingPathComponent(PrivateNetwork.identifierFileName)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        let other = try Root()
        defer { other.cleanup() }
        #expect(try PrivateNetwork.identifier(paths: other.paths) != first)
    }

    /// A symlink in place of the identifier is never followed.
    @Test func identifierRefusesASymlink() throws {
        let root = try Root()
        defer { root.cleanup() }
        let target = root.paths.root.appendingPathComponent("elsewhere")
        try Data(UUID().uuidString.utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: root.paths.root.appendingPathComponent(PrivateNetwork.identifierFileName), withDestinationURL: target)
        #expect(throws: NidoError.unsafePath(PrivateNetwork.identifierFileName)) {
            try PrivateNetwork.identifier(paths: root.paths)
        }
    }

    /// Joining gives the lowest address no other VM has and a new locally administered MAC; a
    /// member keeps its place; leaving clears it.
    @Test func joinTakesTheLowestFreeAddress() throws {
        let root = try Root()
        defer { root.cleanup() }
        try root.makeVM("uno", member: Self.member(1))
        try root.makeVM("tre", member: Self.member(3))
        let bundle = try root.makeVM("nuova")
        var config = try bundle.readConfig()
        try PrivateNetwork.join(&config, bundle: bundle, paths: root.paths)
        let member = try #require(config.privateNetwork)
        #expect(member.address == "10.97.0.2")
        #expect(PrivateNetwork.normalizedMAC(member.macAddress) == member.macAddress)
        #expect(member.macAddress != config.macAddress)
        try PrivateNetwork.join(&config, bundle: bundle, paths: root.paths)
        #expect(config.privateNetwork == member)
        PrivateNetwork.leave(&config)
        #expect(config.privateNetwork == nil)
    }

    @Test func joinRefusesMacSuspendedAndFull() throws {
        let root = try Root()
        defer { root.cleanup() }
        let mac = try root.makeVM("mela", guest: .macos, distribution: nil)
        var macConfig = try mac.readConfig()
        #expect(throws: NidoError.privateNetworkNotForMac("mela")) {
            try PrivateNetwork.join(&macConfig, bundle: mac, paths: root.paths)
        }

        let sleeping = try root.makeVM("dorme")
        var sleepingConfig = try sleeping.readConfig()
        sleepingConfig.suspendedConfigHash = "x"
        try Data("state".utf8).write(to: sleeping.stateURL)
        chmod(sleeping.stateURL.path, 0o600)
        #expect(throws: NidoError.privateNetworkSuspended("dorme")) {
            try PrivateNetwork.join(&sleepingConfig, bundle: sleeping, paths: root.paths)
        }
        // Leaving changes the machine too.
        sleepingConfig.privateNetwork = Self.member(9)
        #expect(throws: NidoError.privateNetworkSuspended("dorme")) {
            try PrivateNetwork.checkNotSuspended(sleeping, sleepingConfig)
        }

        for host in PrivateNetwork.hostAddresses { try root.makeVM("vm-\(host)", member: Self.member(host)) }
        let last = try root.makeVM("ultima")
        var lastConfig = try last.readConfig()
        #expect(throws: NidoError.privateNetworkFull) { try PrivateNetwork.join(&lastConfig, bundle: last, paths: root.paths) }
    }

    /// What the guest runs once to put its address on the card: by MAC, never by interface name.
    @Test func guestCommandPerDistribution() throws {
        let member = Self.member(4)
        for distribution in [LinuxDistribution.debian13, .ubuntu2604, .ubuntu2404] {
            let command = try #require(PrivateNetwork.guestCommand(member, distribution: distribution))
            #expect(command.contains("MACAddress=02:6e:69:64:6f:04") && command.contains("Address=10.97.0.4/24"))
            #expect(command.contains("/etc/systemd/network/60-nido-private.network") && command.contains("networkctl reload"))
        }
        let fedora = try #require(PrivateNetwork.guestCommand(member, distribution: .fedora45))
        #expect(fedora.contains("nmcli") && fedora.contains("02:6e:69:64:6f:04") && fedora.contains("10.97.0.4/24"))
        #expect(PrivateNetwork.guestCommand(member, distribution: nil) == nil)
    }

    /// A new VM made on the private network gets its address from cloud-init, on the card with
    /// its MAC; the first card stays as it was.
    @Test func networkConfigWithThePrivateCard() throws {
        let plain = try CloudInitSeed.networkConfig(macAddress: "02:00:00:00:00:01")
        #expect(try CloudInitSeed.networkConfig(macAddress: "02:00:00:00:00:01", privateNetwork: nil) == plain)
        let text = try CloudInitSeed.networkConfig(macAddress: "02:00:00:00:00:01", privateNetwork: Self.member(5))
        #expect(text.hasPrefix(plain))
        #expect(text.hasSuffix("""
              private:
                match:
                  macaddress: "02:6e:69:64:6f:05"
                dhcp4: false
                addresses: [10.97.0.5/24]

            """))
    }
}
