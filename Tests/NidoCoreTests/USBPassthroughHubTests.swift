// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCore

/// A VM's USB controller without Virtualization: what it holds, and failures on demand.
@MainActor
private final class FakeController: USBAttachTarget {
    var hasController = true
    var held: [String] = []
    var failNext: String?

    func attach(_ device: USBDevice) async throws {
        if let reason = failNext { failNext = nil; throw FakeFailure(reason: reason) }
        held.append(device.id)
    }

    func detach(_ device: USBDevice) async throws {
        if let reason = failNext { failNext = nil; throw FakeFailure(reason: reason) }
        held.removeAll { $0 == device.id }
    }
}

private struct FakeFailure: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

private let stick = USBDevice(vendorID: 0x21c4, productID: 0x3000, serialNumber: "030080000000059D",
                              name: "USB Flash Disk", registryID: 0x1000)
private let serial = USBDevice(vendorID: 0x0403, productID: 0x6001, serialNumber: nil,
                               name: "FT232R USB UART", registryID: 0x2000)

private func linuxConfig() throws -> VMConfig {
    VMConfig(id: UUID(), name: try VMName("alpha"), guest: .linux, cpuCount: 2,
             memoryBytes: 4 << 30, diskBytes: 20 << 30, macAddress: "02:00:00:00:00:01")
}

@MainActor
@Suite struct USBPassthroughHubTests {
    let alpha = try! VMName("alpha")
    let beta = try! VMName("beta")

    /// Two running VMs with a controller each, and the two fake devices given to Nido.
    fileprivate func makeHub() -> (USBPassthroughHub, FakeController, FakeController) {
        let hub = USBPassthroughHub()
        let a = FakeController(), b = FakeController()
        hub.register(alpha, target: a)
        hub.register(beta, target: b)
        hub.deviceConnected(stick)
        hub.deviceConnected(serial)
        return (hub, a, b)
    }

    @Test func attachingAddsTheDeviceOnlyToTheChosenVM() async throws {
        let (hub, a, b) = makeHub()
        try await hub.attach(stick.id, to: alpha)
        #expect(a.held == [stick.id])
        #expect(b.held.isEmpty)
        #expect(hub.attachment(of: stick.id) == alpha)
        #expect(hub.attached(to: alpha) == [stick])
        #expect(hub.attached(to: beta).isEmpty)
        #expect(hub.status().first { $0.device == stick }?.attachedTo == "alpha")
        #expect(hub.status().first { $0.device == serial }?.attachedTo == nil)
    }

    @Test func detachingRemovesTheDevice() async throws {
        let (hub, a, _) = makeHub()
        try await hub.attach(stick.id, to: alpha)
        try await hub.detach(stick.id, from: alpha)
        #expect(a.held.isEmpty)
        #expect(hub.attachment(of: stick.id) == nil)
        await #expect(throws: NidoError.usbDeviceNotAttached("USB Flash Disk")) {
            try await hub.detach(stick.id, from: alpha)
        }
    }

    @Test func aSecondVMCannotTakeADeviceAttachedElsewhere() async throws {
        let (hub, a, b) = makeHub()
        try await hub.attach(stick.id, to: alpha)
        await #expect(throws: NidoError.usbDeviceInUse(device: "USB Flash Disk", vm: "alpha")) {
            try await hub.attach(stick.id, to: beta)
        }
        await #expect(throws: NidoError.usbDeviceInUse(device: "USB Flash Disk", vm: "alpha")) {
            try await hub.detach(stick.id, from: beta)
        }
        #expect(a.held == [stick.id])
        #expect(b.held.isEmpty)
        // Once detached, the other VM can have it.
        try await hub.detach(stick.id, from: alpha)
        try await hub.attach(stick.id, to: beta)
        #expect(b.held == [stick.id])
    }

    @Test func attachingTwiceToTheSameVMIsANoOp() async throws {
        let (hub, a, _) = makeHub()
        try await hub.attach(stick.id, to: alpha)
        try await hub.attach(stick.id, to: alpha)
        #expect(a.held == [stick.id])
    }

    @Test func anAttachUnderWayKeepsTheDeviceFromAnotherVM() async throws {
        let hub = USBPassthroughHub()
        let slow = SlowController()
        let b = FakeController()
        hub.register(alpha, target: slow)
        hub.register(beta, target: b)
        hub.deviceConnected(stick)
        let first = Task { try await hub.attach(stick.id, to: alpha) }
        await slow.waitUntilCalled()
        await #expect(throws: NidoError.usbDeviceInUse(device: "USB Flash Disk", vm: "alpha")) {
            try await hub.attach(stick.id, to: beta)
        }
        slow.finish()
        try await first.value
        #expect(hub.attachment(of: stick.id) == alpha)
        #expect(b.held.isEmpty)
    }

    @Test func aFailedAttachLeavesTheDeviceFree() async throws {
        let (hub, a, b) = makeHub()
        a.failNext = "device busy"
        await #expect(throws: NidoError.usbAttachFailed("device busy")) {
            try await hub.attach(stick.id, to: alpha)
        }
        #expect(hub.attachment(of: stick.id) == nil)
        try await hub.attach(stick.id, to: beta)
        #expect(b.held == [stick.id])
    }

    @Test func aVMThatIsNotRunningInTheAppCannotReceiveADevice() async throws {
        let (hub, _, _) = makeHub()
        let gamma = try VMName("gamma")
        await #expect(throws: NidoError.usbNeedsApp("gamma")) { try await hub.attach(stick.id, to: gamma) }
    }

    @Test func aVMWithoutAControllerIsToldToTurnUSBOn() async throws {
        let (hub, a, _) = makeHub()
        a.hasController = false
        await #expect(throws: NidoError.usbNoController("alpha")) { try await hub.attach(stick.id, to: alpha) }
        #expect(hub.attachment(of: stick.id) == nil)
    }

    @Test func aVMThatStopsReleasesItsDevices() async throws {
        let (hub, _, b) = makeHub()
        try await hub.attach(stick.id, to: alpha)
        try await hub.attach(serial.id, to: alpha)
        hub.unregister(alpha)
        #expect(hub.attached(to: alpha).isEmpty)
        try await hub.attach(stick.id, to: beta)
        #expect(b.held == [stick.id])
        await #expect(throws: NidoError.usbNeedsApp("alpha")) { try await hub.attach(serial.id, to: alpha) }
    }

    @Test func detachAllEmptiesOneVMOnly() async throws {
        let (hub, a, b) = makeHub()
        try await hub.attach(stick.id, to: alpha)
        try await hub.attach(serial.id, to: beta)
        await hub.detachAll(from: alpha)
        #expect(a.held.isEmpty)
        #expect(b.held == [serial.id])
        #expect(hub.attachment(of: serial.id) == beta)
    }

    @Test func anUnpluggedDeviceLeavesTheListAndItsVM() async throws {
        let (hub, _, _) = makeHub()
        try await hub.attach(stick.id, to: alpha)
        hub.deviceDisconnected(registryID: stick.registryID)
        #expect(hub.attachment(of: stick.id) == nil)
        #expect(!hub.status().contains { $0.device.id == stick.id })
        await #expect(throws: NidoError.usbDeviceNotFound(stick.id)) { try await hub.attach(stick.id, to: alpha) }
    }

    /// After a detach macOS reports the device gone and back with a new registry ID: the old ID's
    /// disconnect, arriving after the new connect, must not drop it.
    @Test func aReconnectWithANewRegistryIDKeepsTheDevice() async throws {
        let (hub, _, _) = makeHub()
        let again = USBDevice(vendorID: stick.vendorID, productID: stick.productID,
                              serialNumber: stick.serialNumber, name: stick.name, registryID: 0x1001)
        hub.deviceConnected(again)
        hub.deviceDisconnected(registryID: stick.registryID)
        #expect(hub.status().map(\.device) == [serial, again])
        try await hub.attach(stick.id, to: alpha)
        #expect(hub.attachment(of: again.id) == alpha)
    }

    @Test func devicesAreFoundByIDPrefixOrName() throws {
        let (hub, _, _) = makeHub()
        #expect(try hub.device(matching: stick.id) == stick)
        #expect(try hub.device(matching: "21c4:3000") == stick)
        #expect(try hub.device(matching: "usb flash disk") == stick)
        #expect(try hub.device(matching: "0403") == serial)
        #expect(throws: NidoError.usbDeviceNotFound("abcd")) { try hub.device(matching: "abcd") }
        hub.deviceConnected(USBDevice(vendorID: 0x21c4, productID: 0x3000, serialNumber: "OTHER",
                                      name: "USB Flash Disk", registryID: 0x3000))
        #expect(throws: NidoError.usbDeviceAmbiguous("21c4:3000")) { try hub.device(matching: "21c4:3000") }
        #expect(try hub.device(matching: stick.id) == stick)
    }

    @Test func deviceIDsAreStableAndPrintable() {
        #expect(stick.id == "21c4:3000:030080000000059D")
        // No serial: the registry ID tells two identical devices apart.
        #expect(serial.id == "0403:6001@2000")
        let odd = USBDevice(vendorID: 1, productID: 2, serialNumber: "a b/\u{1b}c", name: "x", registryID: 7)
        #expect(odd.id == "0001:0002:abc")
    }

    @Test func theListIsNeverWrittenToConfig() throws {
        // The hub has no bundle and no path: attachments live only in memory. A config with USB
        // on encodes the setting and nothing about devices.
        var config = try linuxConfig()
        config.usbPassthrough = true
        let json = String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
        #expect(json.contains("\"usbPassthrough\":true"))
        #expect(try VMConfig.decode(JSONEncoder().encode(config)).usbPassthrough)
        config.usbPassthrough = false
        let off = String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
        #expect(!off.contains("usbPassthrough"))
    }

    @Test func theControllerChangesTheStateHashOfLinuxVMsOnly() throws {
        var linux = try linuxConfig()
        let before = linux.stateHash()
        linux.usbPassthrough = true
        #expect(linux.stateHash() != before)
        linux.usbPassthrough = false
        #expect(linux.stateHash() == before)
        var mac = try linuxConfig()
        mac.guest = .macos
        let macBefore = mac.stateHash()
        mac.usbPassthrough = true
        #expect(mac.stateHash() == macBefore)
    }
}

/// A controller whose attach waits until the test lets it finish.
@MainActor
private final class SlowController: USBAttachTarget {
    var hasController = true
    private var called: CheckedContinuation<Void, Never>?
    private var wasCalled = false
    private var release: CheckedContinuation<Void, Never>?

    func attach(_ device: USBDevice) async throws {
        wasCalled = true
        called?.resume()
        called = nil
        await withCheckedContinuation { release = $0 }
    }

    func detach(_ device: USBDevice) async throws {}

    func waitUntilCalled() async {
        if wasCalled { return }
        await withCheckedContinuation { called = $0 }
    }

    func finish() {
        release?.resume()
        release = nil
    }
}
