// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation
import Testing
@testable import NidoCLI
@testable import NidoCore

@MainActor
private final class HeldController: USBAttachTarget {
    var hasController = true
    var held: [String] = []
    func attach(_ device: USBDevice) async throws { held.append(device.id) }
    func detach(_ device: USBDevice) async throws { held.removeAll { $0 == device.id } }
}

private let stick = USBDevice(vendorID: 0x21c4, productID: 0x3000, serialNumber: "030080000000059D",
                              name: "USB Flash Disk", registryID: 0x1000)

/// `nido usb on|off|list|attach|detach` (#14).
@Suite(.italian, .serialized) struct USBCommandTests {
    private struct Env {
        let paths: NidoPaths
        let socketRoot: URL
        init() throws {
            paths = NidoPaths(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("nido-tests-usb-\(UUID().uuidString)", isDirectory: true))
            try paths.ensureRoot()
            socketRoot = URL(fileURLWithPath: "/tmp/nido-usbcli-\(getpid())-\(UInt32.random(in: 0...UInt32.max))")
            try AgentControlServer.prepareDirectory(socketRoot)
        }
        func cleanup() {
            try? FileManager.default.removeItem(at: paths.root)
            try? FileManager.default.removeItem(at: socketRoot)
        }
        var client: USBControlClient { USBControlClient(socketURL: USBControlServer.socketURL(root: socketRoot)) }

        @discardableResult
        func makeVM(
            _ name: String, guest: GuestOS = .linux, distribution: LinuxDistribution = .debian13
        ) throws -> VMBundle {
            try VMBundle.create(config: VMConfig(
                id: UUID(), name: try VMName(name), guest: guest, cpuCount: 2, memoryBytes: 2 << 30,
                diskBytes: 8 << 30, macAddress: "02:00:00:00:00:01", distribution: guest == .linux ? distribution : nil),
                paths: paths)
        }
    }

    @Test func onAndOffChangeOnlyTheSetting() throws {
        let env = try Env()
        defer { env.cleanup() }
        let vm = "web"
        let bundle = try env.makeVM(vm)
        #expect(try CLISupport.usbSet(vm: vm, on: true, paths: env.paths, hostSupported: true)
            == L10n.string("\(vm) can receive USB devices from its next start. Start it in the Nido app, then attach a device (nido usb attach \(vm) <device>).")
            + "\n" + L10n.string("The VM’s kernel needs USB support: Debian’s cloud kernel has none. In a Debian VM, run this once, then restart it:")
                + "\n  " + LinuxDistribution.debianGenericKernelCommand)
        #expect(try bundle.readConfig().usbPassthrough)
        #expect(try CLISupport.usbSet(vm: vm, on: true, paths: env.paths, hostSupported: true)
            == L10n.string("\(vm) can already receive USB devices."))
        #expect(try CLISupport.usbSet(vm: vm, on: false, paths: env.paths, hostSupported: true)
            == L10n.string("\(vm) starts without a USB controller from now on."))
        #expect(try !bundle.readConfig().usbPassthrough)
        #expect(try CLISupport.usbSet(vm: vm, on: false, paths: env.paths, hostSupported: true)
            == L10n.string("\(vm) has no USB controller."))
    }

    /// #34: each catalog guest is told what its kernel needs, and Ubuntu 26.04 nothing.
    @Test func theKernelHintFollowsTheDistribution() throws {
        let env = try Env()
        defer { env.cleanup() }
        let ready = { (vm: String) in
            L10n.string("\(vm) can receive USB devices from its next start. Start it in the Nido app, then attach a device (nido usb attach \(vm) <device>).")
        }
        try env.makeVM("u26", distribution: .ubuntu2604)
        #expect(try CLISupport.usbSet(vm: "u26", on: true, paths: env.paths, hostSupported: true) == ready("u26"))
        try env.makeVM("u24", distribution: .ubuntu2404)
        #expect(try CLISupport.usbSet(vm: "u24", on: true, paths: env.paths, hostSupported: true)
            == ready("u24") + "\n" + L10n.string("Ubuntu 24.04’s kernel has USB storage and keyboards; serial adapters and USB sound also need this package. Run this once:")
            + "\n  sudo apt install linux-modules-extra-$(uname -r)")
        try env.makeVM("f45", distribution: .fedora45)
        #expect(try CLISupport.usbSet(vm: "f45", on: true, paths: env.paths, hostSupported: true)
            == ready("f45") + "\n" + L10n.string("Fedora 45’s kernel has USB storage, keyboards and CDC ACM serial devices; other serial adapters and USB sound also need this package. Run this once:")
            + "\n  sudo dnf install kernel-modules")
    }

    @Test func macOS26IsToldItNeedsMacOS27() throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.makeVM("web")
        #expect(throws: NidoError.usbNeedsMacOS27) {
            try CLISupport.usbSet(vm: "web", on: true, paths: env.paths, hostSupported: false)
        }
        #expect(throws: NidoError.usbNeedsMacOS27) { try CLISupport.usbList(client: env.client, hostSupported: false) }
        #expect(throws: NidoError.usbNeedsMacOS27) {
            try CLISupport.usbAttach(vm: "web", device: "x", paths: env.paths, client: env.client, hostSupported: false)
        }
        #expect(throws: NidoError.usbNeedsMacOS27) {
            try CLISupport.usbDetach(vm: "web", device: "x", paths: env.paths, client: env.client, hostSupported: false)
        }
        #expect(try !bundle.readConfig().usbPassthrough)
        // Its message names macOS 27.
        #expect(NidoError.usbNeedsMacOS27.localizedDescription.contains("macOS 27"))
    }

    @Test func aMacVMAndASuspendedVMAreRefused() throws {
        let env = try Env()
        defer { env.cleanup() }
        try env.makeVM("mac", guest: .macos)
        #expect(throws: NidoError.usbNotForMac("mac")) {
            try CLISupport.usbSet(vm: "mac", on: true, paths: env.paths, hostSupported: true)
        }
        #expect(throws: NidoError.usbNotForMac("mac")) {
            try CLISupport.usbAttach(vm: "mac", device: "x", paths: env.paths, client: env.client, hostSupported: true)
        }
        let bundle = try env.makeVM("sleepy")
        try Data(repeating: 1, count: 64).write(to: bundle.stateURL)
        try bundle.updateConfig { $0.suspendedConfigHash = "abc" }
        let before = try Data(contentsOf: bundle.configURL)
        #expect(throws: NidoError.usbSuspended("sleepy")) {
            try CLISupport.usbSet(vm: "sleepy", on: true, paths: env.paths, hostSupported: true)
        }
        #expect(try Data(contentsOf: bundle.configURL) == before)
    }

    @Test func withoutTheAppTheCLISaysSo() throws {
        let env = try Env()
        defer { env.cleanup() }
        try env.makeVM("web")
        #expect(throws: NidoError.usbAppNotRunning) { try CLISupport.usbList(client: env.client, hostSupported: true) }
        #expect(throws: NidoError.usbAppNotRunning) {
            try CLISupport.usbAttach(vm: "web", device: "x", paths: env.paths, client: env.client, hostSupported: true)
        }
    }

    @Test func listAttachAndDetachGoThroughTheApp() async throws {
        let env = try Env()
        defer { env.cleanup() }
        try env.makeVM("web")
        try env.makeVM("db")
        let (hub, web) = await MainActor.run { () -> (USBPassthroughHub, HeldController) in
            let hub = USBPassthroughHub()
            let web = HeldController()
            hub.register(try! VMName("web"), target: web)
            hub.deviceConnected(stick)
            return (hub, web)
        }
        let server = try USBControlServer.start(root: env.socketRoot) { await hub.handle($0) }
        defer { server.stop() }
        let (paths, client) = (env.paths, env.client)

        let list = try await Task.detached { try CLISupport.usbList(client: client, hostSupported: true) }.value
        let receivers = "web"
        #expect(list == [
            L10n.string("USB devices given to Nido:"),
            "  21c4:3000:030080000000059D  USB Flash Disk  (" + L10n.string("free") + ")",
            L10n.string("VMs that can receive one: \(receivers)"),
        ].joined(separator: "\n"))

        let name = "USB Flash Disk", vm = "web"
        let attached = try await Task.detached {
            try CLISupport.usbAttach(vm: "web", device: "21c4", paths: paths, client: client, hostSupported: true)
        }.value
        #expect(attached == L10n.string("\(name) is attached to \(vm). Before detaching it, unmount it in the VM."))
        #expect(await MainActor.run { web.held } == [stick.id])

        // Another VM can't take it while web holds it.
        await #expect(throws: NidoError.usbDeviceInUse(device: "USB Flash Disk", vm: "web")) {
            try await Task.detached {
                try CLISupport.usbAttach(vm: "db", device: "21c4", paths: paths, client: client, hostSupported: true)
            }.value
        }

        let detached = try await Task.detached {
            try CLISupport.usbDetach(vm: "web", device: "usb flash disk", paths: paths, client: client, hostSupported: true)
        }.value
        #expect(detached == L10n.string("\(name) is detached from \(vm). It goes back to the Mac when Nido quits, or at once from Virtual Machine Accessories in the menu bar."))
        #expect(await MainActor.run { web.held }.isEmpty)

        // db isn't running in the app.
        await #expect(throws: NidoError.usbNeedsApp("db")) {
            try await Task.detached {
                try CLISupport.usbAttach(vm: "db", device: "21c4", paths: paths, client: client, hostSupported: true)
            }.value
        }
    }
}
