// SPDX-License-Identifier: Apache-2.0
import ArgumentParser
import NidoCLI
import NidoCore

/// `nido audio` (#25): sound for a stopped Linux VM, from its next start.
struct AudioCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "audio",
        abstract: L10n.string("Let a stopped Linux VM play sound on the Mac, and hear its microphone only if asked."),
        subcommands: [On.self, Off.self]
    )

    struct On: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "on", abstract: L10n.string("Let a stopped Linux VM play sound on the Mac from its next start."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        @Flag(help: ArgumentHelp(L10n.string("Also let the VM hear the Mac’s microphone.")))
        var microphone = false

        func run() throws {
            print(try CLISupport.audioSet(
                vm: vm, setting: microphone ? .outputAndMicrophone : .output, paths: try CLISupport.preparedPaths()))
        }
    }

    struct Off: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "off", abstract: L10n.string("Start a stopped VM without sound or microphone."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        func run() throws {
            print(try CLISupport.audioSet(vm: vm, setting: nil, paths: try CLISupport.preparedPaths()))
        }
    }
}
