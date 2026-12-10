// SPDX-License-Identifier: Apache-2.0
import Foundation
import NidoCore

/// `nido disk-key import`: the logic, testable without ArgumentParser (#21).
extension CLISupport {
    /// Reads the passphrase of `vm`'s encrypted disk (asked without echo at a terminal, otherwise
    /// one line of stdin), checks that it opens the disk and keeps it in the Keychain. Returns the
    /// line for stdout.
    public static func importDiskPassphrase(
        vm: String, paths: NidoPaths, transfer: DiskKeyTransfer = .system,
        stdinIsTerminal: Bool, readStdinLine: () -> String?, askPassphrase: (String) -> String?
    ) throws -> String {
        let name = try VMName(vm)
        let bundle = try VMBundle.open(name, paths: paths)
        let typed: String
        if stdinIsTerminal {
            guard let line = askPassphrase(L10n.string("Passphrase of \(bundle.displayName)’s disk: ")) else {
                throw CLIError.noTerminalForPassword
            }
            typed = line
        } else {
            typed = readStdinLine() ?? ""
        }
        try transfer.importPassphrase(typed, bundle: bundle, owner: .cliOperation)
        return L10n.string("The passphrase opens \(bundle.displayName)’s disk: it’s in the Keychain now.")
    }
}
