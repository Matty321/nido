// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation
import Virtualization

/// Importing a `.nidovm` made elsewhere (#28): someone else's VM, received as a folder.
///
/// Nothing in the received bundle is trusted. Before any copy, every entry at its top level is
/// checked with `lstat`: a symbolic link, or a name Nido never writes there (`importableNames`),
/// refuses the import; so does a machine file that isn't a plain file of this user with one name
/// (`verifyInnerFiles`). Only the machine files are copied: the disk, the NVRAM (Linux), the
/// auxiliary storage and hardware model (macOS). The config is read and rebuilt as a new VM's:
/// a new id, MAC address and machine identifier, and none of the grants the sender's config asks
/// for (shared folders, Rosetta, clipboard, sound, USB, ports, networks, AI bridge, agent
/// access, an installer ISO path, a key path). The network is the controlled one with no domain
/// allowed. Left behind: logs, host keys, the egress policy, the saved state, snapshots, the
/// agent's files. A Linux seed is rebuilt from the sender's `user-data` with a new instance id,
/// as for a clone. The received bundle is never written to.
extension VMCloner {
    /// The top-level entries Nido writes in a bundle; anything else is refused.
    static let importableNames: Set<String> = [
        "config.json", "disk.img", "nvram.efi", "machine-id.bin", "seed.iso", "auxiliary-storage.img",
        "hardware-model.bin", "authorized_key.pub", "console.log", "console.log.1", "known_hosts",
        "ai-bridge-usage.json", "ai-bridge.log", "ai-bridge.log.1", "egress.json", "egress.log", "egress.log.1",
        "egress-flows.log", "egress-flows.log.1", ".egress.lock", ".suspend-result", ".lock", ".config.lock",
        "state.vzvmsave", ".DS_Store", "gvproxy.log", "ssh-forward.json", "fresh-start.log",
    ]
    /// The files copied from the received bundle: the machine, nothing else.
    static func importedFileNames(for guest: GuestOS) -> [String] {
        switch guest {
        case .linux: ["disk.img", "nvram.efi"]
        case .macos: ["disk.img", "auxiliary-storage.img", "hardware-model.bin"]
        }
    }

    /// The directories Nido writes in a bundle (never copied).
    static let importableDirectories: Set<String> = ["snapshots", "agent-shots", "agent-log", "agent-files"]

    /// Imports the bundle at `source` as the new VM `target`. Refused with `.importRefused` before
    /// anything is created: not a bundle, a VM of this root, a symbolic link, an unexpected entry.
    /// Also refused: `target` taken, a VM of another architecture, too little space.
    @concurrent
    public func importBundle(at source: URL, as target: VMName) async throws -> VMBundle {
        try paths.ensureRoot()
        try checkNameIsFree(target)
        let received = VMBundle(url: source)
        try Self.checkImportable(source, root: paths.root)
        let sent = try received.readConfig()
        try ArchitectureGate.check(sent, host: environment.host)
        try received.verifyInnerFiles(for: sent.guest)
        try checkImportSpace(received, guest: sent.guest)

        let temporary = paths.root.appendingPathComponent(
            ".\(target.rawValue)\(Self.cloningInfix)\(UUID().uuidString)", isDirectory: true)
        guard mkdir(temporary.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            let bundle = VMBundle(url: temporary)
            for name in Self.importedFileNames(for: sent.guest) {
                try MachineFileCopy.flushAndClone(
                    source.appendingPathComponent(name), to: temporary.appendingPathComponent(name),
                    forceCopy: environment.forceCopy)
            }
            let config = Self.importedConfig(sent, name: target)
            try bundle.writeConfig(config)
            let identifier = switch sent.guest {
            case .linux: VZGenericMachineIdentifier().dataRepresentation
            case .macos:
                #if arch(arm64)
                VZMacMachineIdentifier().dataRepresentation
                #else
                throw NidoError.needsAppleSilicon
                #endif
            }
            try MachineFileCopy.writeNewFile(bundle.machineIdentifierURL, data: identifier)
            if sent.guest == .linux, received.hasSeed {
                let userData = CloudInitSeed.userDataForClone(
                    try CloudInitSeed.readFile("user-data", fromISO: received.seedURL))
                try CloudInitSeed.buildISO(
                    at: bundle.seedURL, userData: userData,
                    metaData: CloudInitSeed.metaData(instanceID: config.id, hostname: target),
                    networkConfig: CloudInitSeed.networkConfig(macAddress: config.macAddress),
                    runner: runner)
                try MachineFileCopy.protect(bundle.seedURL)
            }
            try SnapshotStore.syncDirectoryNow(temporary)
            try checkNameIsFree(target)
            let destination = paths.bundleURL(for: target)
            guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw NidoError.alreadyExists(target.rawValue) }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try? SnapshotStore.syncDirectoryNow(paths.root)
            return VMBundle(url: destination)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    /// The received config as a new VM's: what describes the machine stays (system, CPU, memory,
    /// disk size and format, distribution, guest user), every grant and identity is new or off.
    static func importedConfig(_ sent: VMConfig, name: VMName) -> VMConfig {
        var config = sent
        config.schemaVersion = config.writtenSchemaVersion
        config.id = UUID()
        config.name = name
        config.macAddress = VZMACAddress.randomLocallyAdministered().string
        config.suspendedConfigHash = nil
        config.sharedFolders = []
        config.rosetta = false
        config.clipboardSharing = false
        config.aiBridge = nil
        config.agentAccess = nil
        config.portForwards = []
        config.privateNetwork = nil
        config.hostOnly = nil
        config.audio = nil
        config.spiceClipboard = false
        config.usbPassthrough = false
        config.controlledNetwork = true
        config.installerISOPath = nil
        config.sshPublicKeyPath = nil
        config.sshSucceeded = nil
        config.isTemplate = false
        config.disposable = nil
        config.freshBaseID = nil
        config.pendingProvisioning = nil
        return config
    }

    /// Refuses what isn't a bundle made elsewhere, or holds an entry Nido doesn't write.
    static func checkImportable(_ source: URL, root: URL) throws {
        var info = stat()
        guard lstat(source.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
            lstat(source.appendingPathComponent("config.json").path, &info) == 0
        else { throw NidoError.importRefused(L10n.string("not a Nido VM: config.json is missing")) }
        let parent = source.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath().path
        if parent == root.standardizedFileURL.resolvingSymlinksInPath().path {
            throw NidoError.importRefused(L10n.string("this VM is already in Nido: clone it instead"))
        }
        for name in try FileManager.default.contentsOfDirectory(atPath: source.path).sorted() {
            guard lstat(source.appendingPathComponent(name).path, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFLNK:
                throw NidoError.importRefused(L10n.string("symbolic link: \(name)"))
            case S_IFREG where importableNames.contains(name), S_IFDIR where importableDirectories.contains(name):
                continue
            default:
                throw NidoError.importRefused(L10n.string("unexpected file: \(name)"))
            }
        }
    }

    /// Space for the machine files: none beyond the margin when they can be cloned (same APFS
    /// volume), their allocated size otherwise.
    private func checkImportSpace(_ received: VMBundle, guest: GuestOS) throws {
        var needed = SnapshotStore.spaceMargin
        var from = stat(), to = stat()
        let sameVolume = stat(received.url.path, &from) == 0 && stat(paths.root.path, &to) == 0 && from.st_dev == to.st_dev
        if environment.forceCopy || !sameVolume || !environment.supportsCloning(paths.root) {
            for name in Self.importedFileNames(for: guest) {
                needed += try MachineFileCopy.allocatedSize(received.url.appendingPathComponent(name))
            }
        }
        let available = try environment.availableCapacity(paths.root)
        guard available >= needed else { throw NidoError.insufficientSpace(needed: needed, available: available) }
    }
}
