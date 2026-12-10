// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCLI
@testable import NidoCore

/// `nido net host-only <vm> on|off` (#24).
@Suite(.italian) struct HostOnlyCommandTests {
    private struct Env {
        let paths: NidoPaths
        init() throws {
            paths = NidoPaths(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("nido-tests-hostonly-\(UUID().uuidString)", isDirectory: true))
            try paths.ensureRoot()
        }
        func cleanup() { try? FileManager.default.removeItem(at: paths.root) }

        @discardableResult
        func makeVM(_ name: String, guest: GuestOS = .linux, distribution: LinuxDistribution? = .debian13) throws -> VMBundle {
            try VMBundle.create(config: VMConfig(
                id: UUID(), name: try VMName(name), guest: guest, cpuCount: 2, memoryBytes: 2 << 30,
                diskBytes: 8 << 30, macAddress: "02:00:00:00:00:01", distribution: distribution), paths: paths)
        }
    }

    @Test func onGivesBothAddressesAndTheGuestCommand() throws {
        let env = try Env()
        defer { env.cleanup() }
        let vm = "web"
        let bundle = try env.makeVM(vm)
        let text = try CLISupport.netHostOnly(vm: vm, on: true, paths: env.paths)
        let link = try #require(try bundle.readConfig().hostOnly)
        #expect(link.subnet == 1)
        let command = try #require(HostOnlyNetwork.guestCommand(link, distribution: .debian13))
        let (mac, guest) = (link.macSideAddress, link.guestAddress)
        #expect(text == L10n.string("\(vm) has a host-only network: the Mac is \(mac), the VM \(guest). Run this once in the VM so its new network card gets its address:") + "\n  " + command)

        #expect(try CLISupport.netHostOnly(vm: vm, on: true, paths: env.paths)
            == L10n.string("\(vm) already has a host-only network: the Mac is \(mac), the VM \(guest)."))
        #expect(try bundle.readConfig().hostOnly == link)

        #expect(try CLISupport.netHostOnly(vm: vm, on: false, paths: env.paths)
            == L10n.string("\(vm) no longer has a host-only network."))
        #expect(try bundle.readConfig().hostOnly == nil)
        #expect(try CLISupport.netHostOnly(vm: vm, on: false, paths: env.paths)
            == L10n.string("\(vm) has no host-only network."))
    }

    /// A VM of no known distribution (made from an ISO): the addresses and the MAC, no command.
    @Test func onWithoutADistributionNamesTheCard() throws {
        let env = try Env()
        defer { env.cleanup() }
        let vm = "iso"
        let bundle = try env.makeVM(vm, distribution: nil)
        _ = try bundle.updateConfig { $0.madeFromISO = true }
        let text = try CLISupport.netHostOnly(vm: vm, on: true, paths: env.paths)
        let link = try #require(try bundle.readConfig().hostOnly)
        let (mac, guest, card) = (link.macSideAddress, link.guestAddress, link.macAddress)
        #expect(text == L10n.string("\(vm) has a host-only network: the Mac is \(mac). In the VM, give \(guest)/24, no gateway, to the network card with the MAC \(card)."))
    }

    @Test func macVMsAreRefused() throws {
        let env = try Env()
        defer { env.cleanup() }
        try env.makeVM("mac", guest: .macos, distribution: nil)
        #expect(throws: NidoError.hostOnlyNotForMac("mac")) {
            try CLISupport.netHostOnly(vm: "mac", on: true, paths: env.paths)
        }
    }
}
