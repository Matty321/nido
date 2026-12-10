// SPDX-License-Identifier: Apache-2.0
import Foundation

/// USB device passthrough (#14): a USB device of the Mac, given to one running Linux VM and
/// taken back, on macOS 27. See docs/USB-PASSTHROUGH.md.
///
/// macOS decides which app may use a device (the user picks it in the system agent "Virtual
/// Machine Accessories"); Nido only sees the devices given to it, through AccessoryAccess in the
/// app. Nothing is attached by default, each device goes to one VM at a time, and nothing about
/// devices is ever written to a bundle: a VM that stops loses its devices.
public enum USBPassthrough {
    /// macOS 27 on Apple silicon: the only hosts where Virtualization passes a USB device through.
    public static var isHostSupported: Bool {
        #if arch(arm64)
            if #available(macOS 27, *) { return true }
        #endif
        return false
    }
}

/// A USB device macOS gave to Nido, as the hub, the app and `nido usb list` show it.
public struct USBDevice: Hashable, Sendable, Codable {
    public let vendorID: UInt16
    public let productID: UInt16
    /// The device's serial number, when it has one.
    public let serialNumber: String?
    /// The product name the device reports, or a fallback built from its IDs.
    public let name: String
    /// The IORegistry entry of this connection: it changes each time the device comes back (a
    /// detach included), so it identifies a device only when it has no serial number.
    public let registryID: UInt64

    public init(vendorID: UInt16, productID: UInt16, serialNumber: String?, name: String, registryID: UInt64) {
        self.vendorID = vendorID
        self.productID = productID
        let serial = serialNumber.map(Self.printable) ?? ""
        self.serialNumber = serial.isEmpty ? nil : serial
        let shown = ConsoleSanitizer.escapingControls(name).trimmingCharacters(in: .whitespaces)
        self.name = shown.isEmpty ? String(format: "USB %04x:%04x", vendorID, productID) : shown
        self.registryID = registryID
    }

    /// `vvvv:pppp:SERIAL`, stable across reconnects; without a serial number
    /// `vvvv:pppp@<registry ID, hex>`. Only ASCII letters, digits, `-`, `_` and `.` of the serial.
    public var id: String {
        let ids = String(format: "%04x:%04x", vendorID, productID)
        if let serialNumber { return "\(ids):\(serialNumber)" }
        return "\(ids)@\(String(registryID, radix: 16))"
    }

    static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0))
        }))
    }
}

/// One device and the VM holding it (nil when free).
public struct USBDeviceStatus: Codable, Sendable, Equatable {
    public let device: USBDevice
    public let attachedTo: String?

    public init(device: USBDevice, attachedTo: String?) {
        self.device = device
        self.attachedTo = attachedTo
    }
}

/// A running VM's USB controller: `VZUSBController` in the app, a fake in the tests.
@MainActor
public protocol USBAttachTarget: AnyObject {
    /// False for a VM started without `VMConfig.usbPassthrough` (or on a host without support).
    var hasController: Bool { get }
    func attach(_ device: USBDevice) async throws
    func detach(_ device: USBDevice) async throws
}

/// The devices given to Nido and which running VM holds each one. One per app; in memory only.
@MainActor
public final class USBPassthroughHub {
    private var devices: [String: USBDevice] = [:]
    private var attachments: [String: VMName] = [:]
    /// Devices with an attach or detach under way, and the VM it is for.
    private var busy: [String: VMName] = [:]
    fileprivate var targets: [VMName: any USBAttachTarget] = [:]
    /// Called after every change of the list or of an attachment.
    public var onChange: (() -> Void)?

    public init() {}

    // MARK: - Devices (AccessoryAccess)

    /// macOS gave the device to Nido (again: a device back with a new registry ID replaces the old).
    public func deviceConnected(_ device: USBDevice) {
        devices[device.id] = device
        onChange?()
    }

    /// The connection `registryID` is gone: unplugged, given to another app, or about to come
    /// back with a new ID. A device already back under a new ID stays.
    public func deviceDisconnected(registryID: UInt64) {
        guard let device = devices.values.first(where: { $0.registryID == registryID }) else { return }
        devices[device.id] = nil
        attachments[device.id] = nil
        onChange?()
    }

    /// Every device given to Nido, by name, with its VM.
    public func status() -> [USBDeviceStatus] {
        devices.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            .map { USBDeviceStatus(device: $0, attachedTo: (attachments[$0.id] ?? busy[$0.id])?.rawValue) }
    }

    public func attachment(of id: String) -> VMName? { attachments[id] }

    public func attached(to vm: VMName) -> [USBDevice] {
        attachments.filter { $0.value == vm }.keys.compactMap { devices[$0] }.sorted { $0.name < $1.name }
    }

    /// The device whose ID is `selector`; else the only one whose ID starts with it or whose name
    /// is it (case ignored).
    public func device(matching selector: String) throws(NidoError) -> USBDevice {
        if let exact = devices[selector] { return exact }
        let lower = selector.lowercased()
        let found = devices.values.filter {
            $0.id.lowercased().hasPrefix(lower) || $0.name.lowercased() == lower
        }
        guard !found.isEmpty, !lower.isEmpty else { throw .usbDeviceNotFound(selector) }
        guard found.count == 1 else { throw .usbDeviceAmbiguous(selector) }
        return found[0]
    }

    // MARK: - VMs

    /// A VM started in the app: from now on it can receive devices.
    public func register(_ vm: VMName, target: any USBAttachTarget) {
        targets[vm] = target
        onChange?()
    }

    /// The VM stopped (or its window let it go): Virtualization has released its devices.
    public func unregister(_ vm: VMName) {
        targets[vm] = nil
        attachments = attachments.filter { $0.value != vm }
        onChange?()
    }

    /// Whether `vm` runs in this app with a USB controller.
    public func canReceive(_ vm: VMName) -> Bool { targets[vm]?.hasController == true }

    /// Attaches the device `selector` names to `vm`; nothing if it holds it already.
    public func attach(_ selector: String, to vm: VMName) async throws(NidoError) {
        let device = try device(matching: selector)
        if attachments[device.id] == vm { return }
        if let other = attachments[device.id] ?? busy[device.id] {
            throw .usbDeviceInUse(device: device.name, vm: other.rawValue)
        }
        guard let target = targets[vm] else { throw .usbNeedsApp(vm.rawValue) }
        guard target.hasController else { throw .usbNoController(vm.rawValue) }
        busy[device.id] = vm
        onChange?()
        defer {
            busy[device.id] = nil
            onChange?()
        }
        do {
            try await target.attach(device)
        } catch {
            throw .usbAttachFailed(error.localizedDescription)
        }
        // Unplugged or stopped meanwhile: there is no device left to hold.
        guard devices[device.id] != nil, targets[vm] === target else { return }
        attachments[device.id] = vm
    }

    /// Detaches the device `selector` names from `vm`.
    public func detach(_ selector: String, from vm: VMName) async throws(NidoError) {
        let device = try device(matching: selector)
        if let pending = busy[device.id] { throw .usbDeviceInUse(device: device.name, vm: pending.rawValue) }
        guard let holder = attachments[device.id] else { throw .usbDeviceNotAttached(device.name) }
        guard holder == vm else { throw .usbDeviceInUse(device: device.name, vm: holder.rawValue) }
        guard let target = targets[vm] else {
            attachments[device.id] = nil
            onChange?()
            return
        }
        busy[device.id] = vm
        onChange?()
        defer {
            busy[device.id] = nil
            onChange?()
        }
        do {
            try await target.detach(device)
        } catch {
            throw .usbAttachFailed(error.localizedDescription)
        }
        attachments[device.id] = nil
    }

    /// Detaches every device of `vm` (before its state is saved); a failure only drops the record.
    public func detachAll(from vm: VMName) async {
        for device in attached(to: vm) {
            do { try await detach(device.id, from: vm) } catch {
                attachments[device.id] = nil
            }
        }
        onChange?()
    }
}

extension USBPassthroughHub {
    /// The VMs running in the app with a USB controller, by name.
    public var receivers: [String] {
        targets.filter { $0.value.hasController }.keys.map(\.rawValue).sorted()
    }

    /// Answers a `nido usb` request (`USBControlServer`): always with the list as it is after it.
    public func handle(_ request: USBControlRequest) async -> USBControlAnswer {
        var failure: USBFailure?
        do throws(NidoError) {
            switch request.op {
            case .list: break
            case .attach, .detach:
                guard let vm = request.vm, let device = request.device else {
                    throw .usbDeviceNotFound(request.device ?? "")
                }
                let name: VMName
                do { name = try VMName(vm) } catch { throw .usbNeedsApp(vm) }
                if request.op == .attach {
                    try await attach(device, to: name)
                } else {
                    try await detach(device, from: name)
                }
            }
        } catch {
            failure = USBFailure(error)
        }
        return USBControlAnswer(devices: status(), receivers: receivers, failure: failure)
    }
}
