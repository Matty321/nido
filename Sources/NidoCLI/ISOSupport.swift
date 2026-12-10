// SPDX-License-Identifier: Apache-2.0
import Foundation
import NidoCore

/// `nido create --iso`, validated without ArgumentParser.
public struct ISOCreateOptions: Sendable, Equatable {
    public let name: VMName
    /// The ISO's real path (`InstallerMedia.resolve`).
    public let iso: URL
    public let cpuCount: Int
    public let memoryBytes: UInt64
    public let diskBytes: UInt64
}

extension CLISupport {
    // MARK: - create --iso

    /// Validates `create --iso`: every other source (`--image`, `--image-file`, `--ipsw`,
    /// `--from-template`) and every option of cloud-init or macOS (`--ssh-key`, `--user`,
    /// `--account`, `--no-packages`, `--no-guest-tools`, `--agent`) is refused (`.isoConflict`);
    /// the ISO must be an existing file (`NidoError.notFound`). Resources default as for Linux.
    public static func parseISOCreateOptions(
        name: String, iso: String, image: String?, imageFile: String?, ipsw: String?, fromTemplate: String?,
        sshKey: String?, user: String?, account: String?, noPackages: Bool, noGuestTools: Bool, agent: Bool,
        cpus: Int?, memory: String?, disk: String?,
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) throws -> ISOCreateOptions {
        guard image == nil, imageFile == nil, ipsw == nil, fromTemplate == nil, sshKey == nil, user == nil,
            account == nil, !noPackages, !noGuestTools, !agent
        else { throw CLIError.isoConflict }
        let vmName = try VMName(name)
        let memoryBytes = try memory.map(ByteSize.parse)
            ?? ResourceLimits.defaultMemoryBytes(for: .debianBase, physicalMemory: physicalMemory)
        let diskBytes = try ByteSize.parse(disk ?? "20G")
        let resolved = try InstallerMedia.resolve(URL(fileURLWithPath: iso))
        return ISOCreateOptions(
            name: vmName, iso: resolved, cpuCount: cpus ?? 2, memoryBytes: memoryBytes, diskBytes: diskBytes)
    }

    /// Creates the VM and returns the message to print.
    public static func createFromISO(_ options: ISOCreateOptions, paths: NidoPaths, encryptDisk: Bool = false) throws -> String {
        try ResourceLimits.validate(cpuCount: options.cpuCount, memoryBytes: options.memoryBytes)
        if (try? VMBundle.open(options.name, paths: paths)) != nil {
            throw NidoError.alreadyExists(options.name.rawValue)
        }
        var request = ISOVMRequest(
            name: options.name, iso: options.iso, cpuCount: options.cpuCount,
            memoryBytes: options.memoryBytes, diskBytes: options.diskBytes)
        request.encryptDisk = encryptDisk
        _ = try VMFactory(paths: paths, runner: SystemProcessRunner()).createLinuxFromISO(request)
        let name = options.name.rawValue
        return L10n.string("VM \(name) created. Open it in Nido to install the system from the ISO: it has no network until you allow domains with nido net allow \(name).")
    }
}

extension CLISupport {
    // MARK: - iso detach

    /// `nido iso detach <vm>` (#10): the installer ISO of a stopped, not suspended VM made with
    /// `nido create --iso` is no longer attached; the VM then starts from its disk. The ISO file
    /// itself is never touched. Returns the text for stdout.
    public static func isoDetach(vm: String, paths: NidoPaths) throws -> String {
        let name = try VMName(vm)
        let bundle = try VMBundle.open(name, paths: paths)
        var detached = ""
        let config = try editStoppedConfig(bundle, name) { config in
            try InstallerMedia.checkNotSuspended(bundle, config)
            detached = config.installerISOPath ?? ""
            try InstallerMedia.detach(&config)
        }
        return [
            L10n.string("Installer ISO detached from \(config.name.rawValue): \(printable(detached)). The file stays where it is."),
            L10n.string("Takes effect at the next start of \(config.name.rawValue)."),
        ].joined(separator: "\n")
    }
}
