// SPDX-License-Identifier: Apache-2.0
import ArgumentParser
import Darwin
import NidoCLI
import NidoCore

/// `nido disk-key`: the passphrase of a VM's encrypted disk, to move the VM to another Mac or
/// account (#21).
struct DiskKeyCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "disk-key",
        abstract: L10n.string("Show or enter the passphrase of a VM’s encrypted disk."),
        discussion: L10n.string("The passphrase is in this Mac’s Keychain. To open the VM on another Mac or account, show it here and enter it there with nido disk-key import."),
        subcommands: [Show.self, Import.self]
    )

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "show",
            abstract: L10n.string("Show the passphrase of a VM’s encrypted disk."),
            discussion: L10n.string("Nido asks for Touch ID or the Mac password first. The passphrase goes to standard output only."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        func run() async throws {
            let bundle = try VMBundle.open(try VMName(vm), paths: try CLISupport.preparedPaths())
            let passphrase = try await DiskKeyTransfer.reveal(
                config: try bundle.readConfig(), keys: KeychainDiskKeyStore(), owner: LocalOwnerAuthenticator())
            print(passphrase.value)
        }
    }

    struct Import: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "import",
            abstract: L10n.string("Enter the passphrase of a VM’s encrypted disk, for a VM moved here."),
            discussion: L10n.string("Asked without echo at a terminal, otherwise read from one line of standard input. Nido keeps it only if it opens the disk, and only while the VM is stopped."))

        @Argument(help: ArgumentHelp(L10n.string("VM name.")))
        var vm: String

        func run() throws {
            print(try CLISupport.importDiskPassphrase(
                vm: vm, paths: try CLISupport.preparedPaths(), stdinIsTerminal: isatty(STDIN_FILENO) == 1,
                readStdinLine: { readLine(strippingNewline: true) },
                askPassphrase: { CLISupport.readPassphrase(prompt: $0) }))
        }
    }
}

/// `nido encrypt-disk`: gives a stopped Linux VM an encrypted disk (#22).
struct EncryptDiskCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "encrypt-disk",
        abstract: L10n.string("Encrypt the disk of a stopped Linux VM."),
        discussion: L10n.string("The disk is copied into a new encrypted image, with its passphrase in the Keychain, and the unencrypted file is deleted. Not for a suspended VM or one with snapshots: they hold the disk unencrypted. Copies made earlier, such as clones and backups, stay unencrypted.")
    )

    @Argument(help: ArgumentHelp(L10n.string("VM name.")))
    var vm: String

    @Flag(help: ArgumentHelp(L10n.string("Encrypt without asking for confirmation.")))
    var yes = false

    func run() async throws {
        let name = try VMName(vm)
        let bundle = try VMBundle.open(name, paths: try CLISupport.preparedPaths())
        guard yes || Terminal.confirm(L10n.string("Encrypt the disk of \(name.rawValue)? It can’t be turned back into a plain disk. [y/N] ")) else {
            Terminal.error(L10n.string("Encryption canceled."))
            throw ExitCode.failure
        }
        try await DiskConversion.system.encrypt(bundle: bundle, owner: .cliOperation)
        print(L10n.string("\(name.rawValue)’s disk is encrypted now, with its passphrase in the Keychain."))
    }
}

/// `nido convert-disk <vm>` (#27): the raw disk of a stopped macOS VM becomes an ASIF image.
struct ConvertDiskCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "convert-disk",
        abstract: L10n.string("Convert the raw disk of a stopped macOS VM to ASIF, so it stays small when copied."),
        discussion: L10n.string("The disk is copied into a new ASIF image of the same size, which then replaces it; the VM keeps its data. Not for a suspended VM. Snapshots keep their raw copies.")
    )

    @Argument(help: ArgumentHelp(L10n.string("VM name.")))
    var vm: String

    func run() async throws {
        let name = try VMName(vm)
        let bundle = try VMBundle.open(name, paths: try CLISupport.preparedPaths())
        try await MacDiskConversion.system.convert(bundle: bundle, owner: .cliOperation)
        print(L10n.string("\(name.rawValue)’s disk is an ASIF image now."))
    }
}
