// SPDX-License-Identifier: Apache-2.0
import Foundation
import NidoCore

/// `nido usb on|off|list|attach|detach` (#14): the logic, testable without ArgumentParser.
/// `on`/`off` change a stopped Linux VM's setting; the others ask the app, the only process that
/// can receive USB devices, over `USBControlServer`'s socket.
extension CLISupport {
    /// Gives a stopped Linux VM a USB controller from its next start (`on`), or takes it away.
    public static func usbSet(
        vm: String, on: Bool, paths: NidoPaths, hostSupported: Bool = USBPassthrough.isHostSupported
    ) throws -> String {
        guard hostSupported else { throw NidoError.usbNeedsMacOS27 }
        let name = try VMName(vm)
        let bundle = try VMBundle.open(name, paths: paths)
        let shown = name.rawValue
        var was = false
        var distribution: LinuxDistribution?
        _ = try editStoppedConfig(bundle, name) { config in
            distribution = config.linuxDistribution
            guard config.guest == .linux else { throw NidoError.usbNotForMac(shown) }
            was = config.usbPassthrough
            guard was != on else { return }
            if bundle.hasSuspendedState(config) { throw NidoError.usbSuspended(shown) }
            config.usbPassthrough = on
        }
        switch (on, was) {
        case (true, true): return L10n.string("\(shown) can already receive USB devices.")
        case (true, false):
            let ready = L10n.string("\(shown) can receive USB devices from its next start. Start it in the Nido app, then attach a device (nido usb attach \(shown) <device>).")
            guard let hint = USBKernelHint.forGuest(distribution) else { return ready }
            return ready + "\n" + hint.text + "\n  " + hint.command
        case (false, true): return L10n.string("\(shown) starts without a USB controller from now on.")
        case (false, false): return L10n.string("\(shown) has no USB controller.")
        }
    }

    /// The devices macOS gave to the app, and which VM holds each.
    public static func usbList(
        client: USBControlClient = USBControlClient(), hostSupported: Bool = USBPassthrough.isHostSupported
    ) throws -> String {
        guard hostSupported else { throw NidoError.usbNeedsMacOS27 }
        let answer = try ask(client, USBControlRequest(op: .list))
        var lines: [String]
        if answer.devices.isEmpty {
            lines = [L10n.string("No USB device given to Nido. Connect one, then choose “Use with Nido” in the menu bar item Virtual Machine Accessories.")]
        } else {
            lines = [L10n.string("USB devices given to Nido:")]
            for status in answer.devices {
                let device = status.device
                let holder = status.attachedTo.map { L10n.string("attached to \($0)") } ?? L10n.string("free")
                lines.append("  \(ConsoleSanitizer.echoable(device.id))  \(ConsoleSanitizer.echoable(device.name))  (\(holder))")
            }
        }
        if answer.receivers.isEmpty {
            lines.append(L10n.string("No VM can receive one now: turn USB devices on for a stopped Linux VM (nido usb on <vm>) and start it in the app."))
        } else {
            let names = answer.receivers.joined(separator: ", ")
            lines.append(L10n.string("VMs that can receive one: \(names)"))
        }
        return lines.joined(separator: "\n")
    }

    /// Attaches a device to a VM running in the app.
    public static func usbAttach(
        vm: String, device: String, paths: NidoPaths, client: USBControlClient = USBControlClient(),
        hostSupported: Bool = USBPassthrough.isHostSupported
    ) throws -> String {
        let name = try usbTarget(vm, paths: paths, hostSupported: hostSupported)
        let answer = try ask(client, USBControlRequest(op: .attach, vm: name.rawValue, device: device))
        let shown = answer.devices.first { $0.attachedTo == name.rawValue && $0.device.matches(device) }?.device.name ?? device
        return L10n.string("\(ConsoleSanitizer.echoable(shown)) is attached to \(name.rawValue). Before detaching it, unmount it in the VM.")
    }

    /// Detaches a device from a VM running in the app. It stays given to Nido until the app quits
    /// or the user gives it back in Virtual Machine Accessories.
    public static func usbDetach(
        vm: String, device: String, paths: NidoPaths, client: USBControlClient = USBControlClient(),
        hostSupported: Bool = USBPassthrough.isHostSupported
    ) throws -> String {
        let name = try usbTarget(vm, paths: paths, hostSupported: hostSupported)
        let answer = try ask(client, USBControlRequest(op: .detach, vm: name.rawValue, device: device))
        let shown = answer.devices.first { $0.device.matches(device) }?.device.name ?? device
        return L10n.string("\(ConsoleSanitizer.echoable(shown)) is detached from \(name.rawValue). It goes back to the Mac when Nido quits, or at once from Virtual Machine Accessories in the menu bar.")
    }

    private static func usbTarget(_ vm: String, paths: NidoPaths, hostSupported: Bool) throws -> VMName {
        guard hostSupported else { throw NidoError.usbNeedsMacOS27 }
        let name = try VMName(vm)
        let config = try VMBundle.open(name, paths: paths).readConfig()
        guard config.guest == .linux else { throw NidoError.usbNotForMac(name.rawValue) }
        return name
    }

    private static func ask(_ client: USBControlClient, _ request: USBControlRequest) throws -> USBControlAnswer {
        let answer = try client.send(request)
        if let failure = answer.failure { throw failure.error }
        return answer
    }
}

extension USBDevice {
    /// Whether `selector` names this device as `USBPassthroughHub.device(matching:)` reads it.
    func matches(_ selector: String) -> Bool {
        let lower = selector.lowercased()
        return id == selector || (!lower.isEmpty && (id.lowercased().hasPrefix(lower) || name.lowercased() == lower))
    }
}
