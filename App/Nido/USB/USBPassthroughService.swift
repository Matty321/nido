// SPDX-License-Identifier: Apache-2.0
import Foundation
import IOKit
import NidoCore
import Observation
import Security
import Virtualization
#if arch(arm64)
    // Weak: the framework exists only from macOS 27, and the app also runs on macOS 26.
    @_weakLinked import AccessoryAccess
#endif

/// USB devices for the VMs of this app (#14): the devices macOS gave to Nido (AccessoryAccess),
/// which running VM holds each (`USBPassthroughHub`), and the socket `nido usb` talks to.
/// One per app; nothing is persisted.
@MainActor
@Observable
final class USBPassthroughService {
    enum Availability: Equatable {
        case available
        /// macOS 26, or an Intel Mac.
        case needsMacOS27
        /// A build without the USB entitlement (an ad hoc or development signature).
        case notSigned
    }

    nonisolated static let entitlement = "com.apple.developer.accessory-access.usb"

    let availability: Availability
    @ObservationIgnored let hub = USBPassthroughHub()
    /// The devices given to Nido and their VMs, refreshed at every change of the hub.
    private(set) var devices: [USBDeviceStatus] = []
    /// The VMs running in this app with a USB controller.
    private(set) var receivers: [String] = []

    @ObservationIgnored private var server: USBControlServer?
    @ObservationIgnored private var listener: AnyObject?
    /// `AAUSBAccessory` by registry ID (typed `AnyObject`: the class exists only on macOS 27).
    @ObservationIgnored private var accessories: [UInt64: AnyObject] = [:]

    init(availability: Availability = USBPassthroughService.currentAvailability()) {
        self.availability = availability
        hub.onChange = { [weak self] in self?.refresh() }
    }

    var isAvailable: Bool { availability == .available }

    nonisolated static func currentAvailability() -> Availability {
        guard USBPassthrough.isHostSupported else { return .needsMacOS27 }
        return hasEntitlement() ? .available : .notSigned
    }

    /// Whether this process is signed with the USB entitlement (only with Nido's provisioning
    /// profile; without it AccessoryAccess refuses every listener).
    nonisolated static func hasEntitlement() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, entitlement as CFString, nil)
        return (value as? Bool) == true
    }

    /// Listens for devices (when available) and serves `nido usb`; `serveSocket` false for a
    /// test root, so a UI test never takes the socket of the Nido the user runs.
    func start(serveSocket: Bool) {
        startListening()
        guard serveSocket, server == nil else { return }
        let availability = availability
        let hub = hub
        server = try? USBControlServer.start { request in
            switch availability {
            case .needsMacOS27: USBControlAnswer(failure: .needsMacOS27)
            case .notSigned: USBControlAnswer(failure: .unavailableInBuild)
            case .available: await hub.handle(request)
            }
        }
    }

    func stop() {
        server?.stop()
        server = nil
    }

    private func refresh() {
        devices = hub.status()
        receivers = hub.receivers
    }

    // MARK: - VMs

    /// A VM of this app started: it can receive devices if it has its controller.
    func vmRunning(_ name: VMName, machine: VZVirtualMachine, usbEnabled: Bool) {
        guard isAvailable else { return }
        #if arch(arm64)
            if #available(macOS 27, *) {
                hub.register(name, target: MachineUSBTarget(machine: machine, enabled: usbEnabled, service: self))
            }
        #endif
    }

    /// The VM stopped: Virtualization released its devices.
    func vmEnded(_ name: VMName) {
        hub.unregister(name)
    }

    // MARK: - Devices

    private func startListening() {
        #if arch(arm64)
            guard isAvailable, listener == nil, #available(macOS 27, *) else { return }
            let listener = AccessoryListener(service: self)
            self.listener = listener
            AAUSBAccessoryManager.shared.registerListener(listener, matchingCriteria: []) { [weak self] list, _ in
                Task { @MainActor in
                    for accessory in list { self?.connected(accessory) }
                }
            }
        #endif
    }

    #if arch(arm64)
        @available(macOS 27, *)
        fileprivate func connected(_ accessory: AAUSBAccessory) {
            accessories[accessory.registryID] = accessory
            hub.deviceConnected(Self.device(accessory))
        }

        fileprivate func disconnected(registryID: UInt64) {
            accessories[registryID] = nil
            hub.deviceDisconnected(registryID: registryID)
        }

        @available(macOS 27, *)
        fileprivate func accessory(_ registryID: UInt64) -> AAUSBAccessory? {
            accessories[registryID] as? AAUSBAccessory
        }

        /// IDs from the device descriptor; name and serial number from the IORegistry entry.
        @available(macOS 27, *)
        static func device(_ accessory: AAUSBAccessory) -> USBDevice {
            let descriptor = [UInt8](accessory.deviceDescriptorData)
            func word(_ at: Int) -> UInt16 {
                descriptor.count > at + 1 ? UInt16(descriptor[at]) | UInt16(descriptor[at + 1]) << 8 : 0
            }
            let strings = registryStrings(accessory.registryID)
            return USBDevice(
                vendorID: word(8), productID: word(10), serialNumber: strings.serial,
                name: strings.name ?? "", registryID: accessory.registryID)
        }
    #endif

    nonisolated static func registryStrings(_ registryID: UInt64) -> (name: String?, serial: String?) {
        guard let matching = IORegistryEntryIDMatching(registryID) else { return (nil, nil) }
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard entry != 0 else { return (nil, nil) }
        defer { IOObjectRelease(entry) }
        func string(_ keys: [String]) -> String? {
            for key in keys {
                if let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String, !value.isEmpty {
                    return value
                }
            }
            return nil
        }
        return (string(["kUSBProductString", "USB Product Name"]),
                string(["kUSBSerialNumberString", "USB Serial Number"]))
    }
}

#if arch(arm64)
    /// AccessoryAccess's callbacks, handed to the main actor.
    @available(macOS 27, *)
    private final class AccessoryListener: NSObject, AAUSBAccessoryListener, @unchecked Sendable {
        private weak var service: USBPassthroughService?

        init(service: USBPassthroughService) {
            self.service = service
        }

        func usbAccessoryDidConnect(_ accessory: AAUSBAccessory) {
            Task { @MainActor [weak service] in service?.connected(accessory) }
        }

        func usbAccessoryDidDisconnect(_ accessory: AAUSBAccessory) {
            let id = accessory.registryID
            Task { @MainActor [weak service] in service?.disconnected(registryID: id) }
        }
    }

    /// A running machine's first USB controller. The VM runs on the main queue (`VMSession`), so
    /// attach and detach are called from the main actor.
    @available(macOS 27, *)
    @MainActor
    private final class MachineUSBTarget: USBAttachTarget {
        private let controller: VZUSBController?
        private weak var service: USBPassthroughService?
        private var attached: [String: VZUSBPassthroughDevice] = [:]
        let hasController: Bool

        init(machine: VZVirtualMachine, enabled: Bool, service: USBPassthroughService) {
            // A VM made from an ISO has a controller for its installer drive: it counts only with
            // the VM's USB setting on.
            controller = machine.usbControllers.first
            hasController = enabled && controller != nil
            self.service = service
        }

        func attach(_ device: USBDevice) async throws {
            guard let controller, let accessory = service?.accessory(device.registryID) else {
                throw NidoError.usbDeviceNotFound(device.name)
            }
            let passthrough = try VZUSBPassthroughDevice(configuration: VZUSBPassthroughDeviceConfiguration(device: accessory))
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                controller.attach(device: passthrough) { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                }
            }
            attached[device.id] = passthrough
        }

        func detach(_ device: USBDevice) async throws {
            guard let controller, let passthrough = attached[device.id] else { return }
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                controller.detach(device: passthrough) { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                }
            }
            attached[device.id] = nil
        }
    }
#endif
