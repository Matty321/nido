// SPDX-License-Identifier: Apache-2.0
import ArgumentParser
import Foundation
import NidoCLI
import NidoCore

/// `nido iso detach <vm>`: the installer ISO of a VM made with `nido create --iso`.
struct ISOCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "iso",
        abstract: L10n.string("Manage the installer ISO of a VM made with nido create --iso."),
        subcommands: [Detach.self]
    )

    struct Detach: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "detach",
            abstract: L10n.string("Detach the installer ISO from a stopped VM: it then starts from its disk."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        func run() throws {
            print(try CLISupport.isoDetach(vm: vm, paths: try CLISupport.preparedPaths()))
        }
    }
}
