// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCLI
@testable import NidoCore

/// `nido net private <vm> on|off` (#12).
@Suite(.italian) struct PrivateNetworkCommandTests {
    private struct Env {
        let paths: NidoPaths
        init() throws {
            paths = NidoPaths(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("nido-tests-private-\(UUID().uuidString)", isDirectory: true))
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

    @Test func onGivesTheAddressAndTheGuestCommand() throws {
        let env = try Env()
        defer { env.cleanup() }
        let vm = "web"
        let bundle = try env.makeVM(vm)
        let text = try CLISupport.netPrivate(vm: "web", on: true, paths: env.paths)
        let member = try #require(try bundle.readConfig().privateNetwork)
        #expect(member.address == "10.97.0.1")
        let command = try #require(PrivateNetwork.guestCommand(member, distribution: .debian13))
        let address = member.address
        #expect(text == L10n.string("\(vm) is on the private network with the address \(address). Run this once in the VM so its second network card gets it:") + "\n  " + command)

        #expect(try CLISupport.netPrivate(vm: "web", on: true, paths: env.paths)
            == L10n.string("\(vm) is already on the private network, with the address \(address)."))
        #expect(try bundle.readConfig().privateNetwork == member)

        #expect(try CLISupport.netPrivate(vm: "web", on: false, paths: env.paths)
            == L10n.string("\(vm) left the private network."))
        #expect(try bundle.readConfig().privateNetwork == nil)
        #expect(try CLISupport.netPrivate(vm: "web", on: false, paths: env.paths)
            == L10n.string("\(vm) isn’t on the private network."))
    }

    /// A VM of no known distribution (made from an ISO): the address and the MAC, no command.
    @Test func onWithoutADistributionNamesTheCard() throws {
        let env = try Env()
        defer { env.cleanup() }
        let vm = "iso"
        let bundle = try env.makeVM(vm, distribution: nil)
        _ = try bundle.updateConfig { $0.madeFromISO = true }
        let text = try CLISupport.netPrivate(vm: "iso", on: true, paths: env.paths)
        let member = try #require(try bundle.readConfig().privateNetwork)
        let (address, mac) = (member.address, member.macAddress)
        #expect(text == L10n.string("\(vm) is on the private network with the address \(address). In the VM, give that address (/24, no gateway) to the network card with the MAC \(mac)."))
    }

    @Test func refusals() throws {
        let env = try Env()
        defer { env.cleanup() }
        try env.makeVM("mela", guest: .macos, distribution: nil)
        #expect(throws: NidoError.privateNetworkNotForMac("mela")) {
            try CLISupport.netPrivate(vm: "mela", on: true, paths: env.paths)
        }
        let running = try env.makeVM("attiva")
        let lock = try BundleLock.acquire(running, owner: .cli)
        #expect(throws: NidoError.vmMustBeStopped("attiva")) {
            try CLISupport.netPrivate(vm: "attiva", on: true, paths: env.paths)
        }
        lock.release()
        #expect(try running.readConfig().privateNetwork == nil)
    }
}
