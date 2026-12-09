// SPDX-License-Identifier: Apache-2.0
import Foundation
import NidoCore

/// `nido net forward list|add|remove`: the port forwards of a VM (`VMConfig.portForwards`), the
/// logic testable without ArgumentParser. Changed only on a stopped VM that uses the controlled
/// network (gvproxy, which holds the forwards, runs only there); every change is checked with
/// `PortForward.validate` and takes effect at the next start.
extension CLISupport {
    /// The forwards of `vm`, one per line.
    public static func netForwardList(vm: String, paths: NidoPaths) throws -> String {
        let name = try VMName(vm)
        let forwards = try VMBundle.open(name, paths: paths).readConfig().portForwards
        guard !forwards.isEmpty else { return L10n.string("No port forwards for \(name.rawValue).") }
        return ([L10n.string("Port forwards for \(name.rawValue):")]
            + forwards.map { "  127.0.0.1:\($0.hostPort) → \($0.guestPort)" }).joined(separator: "\n")
    }

    /// Adds the forward `spec` (`macPort:guestPort`, ASCII digits) to a stopped VM on the
    /// controlled network. Returns the text for stdout.
    public static func netForwardAdd(vm: String, spec: String, paths: NidoPaths) throws -> String {
        let name = try VMName(vm)
        let bundle = try VMBundle.open(name, paths: paths)
        let parts = spec.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let hostPort = port(parts[0]), let guestPort = port(parts[1]) else { throw usage }
        let forward = PortForward(hostPort: hostPort, guestPort: guestPort)
        let config = try editStoppedConfig(bundle, name) { config in
            guard config.controlledNetwork == true else {
                throw NidoError.invalidPortForward(L10n.string("\(name.rawValue) doesn’t use the controlled network"))
            }
            let forwards = config.portForwards + [forward]
            try PortForward.validate(forwards)
            config.portForwards = forwards
        }
        return [
            L10n.string("Port forward: 127.0.0.1:\(String(hostPort)) → port \(String(guestPort)) of \(config.name.rawValue)."),
            L10n.string("Takes effect at the next start of \(config.name.rawValue)."),
            L10n.string("Any program on this Mac can connect to 127.0.0.1:\(String(hostPort))."),
        ].joined(separator: "\n")
    }

    /// Removes the forward on the Mac port `macPort` from a stopped VM. Returns the text for stdout.
    public static func netForwardRemove(vm: String, macPort: String, paths: NidoPaths) throws -> String {
        let name = try VMName(vm)
        let bundle = try VMBundle.open(name, paths: paths)
        guard let hostPort = port(Substring(macPort)) else { throw usage }
        let config = try editStoppedConfig(bundle, name) { config in
            guard config.portForwards.contains(where: { $0.hostPort == hostPort }) else {
                throw NidoError.invalidPortForward(L10n.string("no forward uses the Mac port \(String(hostPort))"))
            }
            config.portForwards.removeAll { $0.hostPort == hostPort }
        }
        return [
            L10n.string("Port forward removed: 127.0.0.1:\(String(hostPort))."),
            L10n.string("Takes effect at the next start of \(config.name.rawValue)."),
        ].joined(separator: "\n")
    }

    private static var usage: NidoError {
        .invalidPortForward(L10n.string("write it as macPort:guestPort, for example 8080:80"))
    }

    /// A port number written with 1 to 5 ASCII digits, at most 65535; nil otherwise (no sign,
    /// no spaces, no other digits). 0 passes: `PortForward.validate` names it.
    private static func port(_ text: Substring) -> UInt16? {
        guard (1...5).contains(text.utf8.count), text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return UInt16(text)
    }
}
