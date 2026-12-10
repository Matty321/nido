// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation
import Testing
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

/// A short private root (a socket path must fit in `sun_path`).
private func makeRoot() throws -> URL {
    let root = URL(fileURLWithPath: "/tmp/nido-usb-\(getpid())-\(UInt32.random(in: 0...UInt32.max))")
    try AgentControlServer.prepareDirectory(root)
    return root
}

@Suite(.serialized) struct USBControlTests {
    @Test func theCLIAttachesAndDetachesThroughTheAppsSocket() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (hub, alpha) = await MainActor.run { () -> (USBPassthroughHub, HeldController) in
            let hub = USBPassthroughHub()
            let alpha = HeldController()
            hub.register(try! VMName("alpha"), target: alpha)
            hub.register(try! VMName("beta"), target: HeldController())
            hub.deviceConnected(stick)
            return (hub, alpha)
        }
        let server = try USBControlServer.start(root: root) { await hub.handle($0) }
        defer { server.stop() }
        let client = USBControlClient(socketURL: USBControlServer.socketURL(root: root))
        let url = client.socketURL

        var info = stat()
        #expect(lstat(url.path, &info) == 0 && info.st_mode & 0o777 == 0o600)

        let list = try await Task.detached { try client.send(USBControlRequest(op: .list)) }.value
        #expect(list.devices == [USBDeviceStatus(device: stick, attachedTo: nil)])
        #expect(list.receivers == ["alpha", "beta"])
        #expect(list.failure == nil)

        let attached = try await Task.detached {
            try client.send(USBControlRequest(op: .attach, vm: "alpha", device: "21c4:3000"))
        }.value
        #expect(attached.failure == nil)
        #expect(attached.devices == [USBDeviceStatus(device: stick, attachedTo: "alpha")])
        #expect(await MainActor.run { alpha.held } == [stick.id])

        let refused = try await Task.detached {
            try client.send(USBControlRequest(op: .attach, vm: "beta", device: stick.id))
        }.value
        #expect(refused.failure == .deviceInUse(device: "USB Flash Disk", vm: "alpha"))
        #expect(refused.failure?.error == .usbDeviceInUse(device: "USB Flash Disk", vm: "alpha"))

        let detached = try await Task.detached {
            try client.send(USBControlRequest(op: .detach, vm: "alpha", device: stick.id))
        }.value
        #expect(detached.failure == nil)
        #expect(detached.devices == [USBDeviceStatus(device: stick, attachedTo: nil)])
        #expect(await MainActor.run { alpha.held }.isEmpty)

        let stranger = try await Task.detached {
            try client.send(USBControlRequest(op: .attach, vm: "gamma", device: stick.id))
        }.value
        #expect(stranger.failure == .needsApp("gamma"))
    }

    @Test func noAppMeansAppNotRunning() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = USBControlClient(socketURL: USBControlServer.socketURL(root: root))
        #expect(throws: NidoError.usbAppNotRunning) { try client.send(USBControlRequest(op: .list)) }
    }

    @Test func stopRemovesTheSocket() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try USBControlServer.start(root: root) { _ in USBControlAnswer() }
        let url = USBControlServer.socketURL(root: root)
        #expect(FileManager.default.fileExists(atPath: url.path))
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func everyUSBErrorCrossesTheSocketUnchanged() throws {
        let errors: [NidoError] = [
            .usbNeedsMacOS27, .usbUnavailableInBuild, .usbAppNotRunning, .usbNeedsApp("a"), .usbNotForMac("a"),
            .usbNoController("a"), .usbDeviceNotFound("x"), .usbDeviceAmbiguous("x"), .usbDeviceNotAttached("d"),
            .usbDeviceInUse(device: "d", vm: "a"), .usbAttachFailed("r"),
        ]
        for error in errors {
            let wire = try JSONDecoder().decode(USBFailure.self, from: JSONEncoder().encode(USBFailure(error)))
            #expect(wire.error == error)
        }
    }
}
