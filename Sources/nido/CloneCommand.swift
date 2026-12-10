// SPDX-License-Identifier: Apache-2.0
import ArgumentParser
import NidoCLI
import NidoCore

struct CloneCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "clone",
        abstract: L10n.string("Copy a stopped VM under a new name."),
        discussion: L10n.string("The copy gets a new network address and a new identity (Linux: cloud-init sets it up as a new machine, with its own host name and SSH host keys; macOS: a new machine identifier, and the command lists the steps to run once in the guest for SSH keys and names). Rosetta is copied; shared folders, snapshots and the suspended state are not (the copy starts without shared folders).")
    )

    @Argument(help: ArgumentHelp(L10n.string("Name of the VM to copy.")))
    var source: String

    @Argument(help: ArgumentHelp(L10n.string("Name of the new VM (letters, digits, '.', '_', '-').")))
    var name: String

    @Flag(name: .customLong("new-disk-key"), help: ArgumentHelp(L10n.string("For an encrypted disk: give the copy its own passphrase (a full copy of the disk, slower). Without it the copy shares the original's passphrase, in its own Keychain item.")))
    var newDiskKey = false

    func run() async throws {
        print(try await CLISupport.cloneVM(
            source: source, target: name, paths: try CLISupport.preparedPaths(), diskKey: newDiskKey ? .new : .shared))
    }
}

/// `nido import` (#28).
struct ImportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "import",
        abstract: L10n.string("Import a VM folder (.nidovm) made on another Mac or account."),
        discussion: L10n.string("Nothing in the folder is trusted: a symbolic link or a file Nido doesn’t write refuses the import. Only the machine is copied (disk and firmware files); the VM gets a new identity and none of the sender’s grants (shared folders, Rosetta, clipboard, sound, USB, ports, networks), and its network is the controlled one with no domain allowed. The folder itself is left as it is.")
    )

    @Argument(help: ArgumentHelp(L10n.string("Path of the .nidovm folder.")))
    var path: String

    @Option(help: ArgumentHelp(L10n.string("Name of the new VM (default: the folder’s name).")))
    var name: String?

    func run() async throws {
        print(try await CLISupport.importVM(path: path, name: name, paths: try CLISupport.preparedPaths()))
    }
}
