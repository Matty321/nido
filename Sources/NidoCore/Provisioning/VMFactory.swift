// SPDX-License-Identifier: Apache-2.0
import Foundation
import Synchronization
import Virtualization

/// Parameters for creating a Linux VM from a base disk image.
public struct LinuxVMRequest: Sendable {
    public var name: VMName
    public var baseImage: URL
    public var cpuCount: Int
    public var memoryBytes: UInt64
    public var diskBytes: UInt64
    public var publicKey: String
    /// What cloud-init sets up on the first boot; `.empty` keeps the user-data of Nido before M3c.
    public var profile: ProvisioningProfile
    /// Path of the `.pub` file `publicKey` was read from, recorded in the config for later SSH use.
    public var sshPublicKeyPath: String?
    /// Phase 2 chosen in the app's wizard, recorded in the config (never in the seed).
    public var pendingProvisioning: PendingProvisioning?
    /// The catalog distribution `baseImage` is (a file of the user's own: Debian 13, as before
    /// Ubuntu). Chooses the time client of the seed and the base list of the controlled network.
    public var distribution: LinuxDistribution
    /// Put the VM on Nido's private network (#12): an address is given out when the bundle is
    /// made, and the seed's `network-config` puts it on the second card from the first boot.
    public var privateNetwork = false
    /// An encrypted disk (#17, `VMConfig.diskFormat`): the base image is copied into an AES-256
    /// ASIF image whose passphrase goes to the Keychain.
    public var encryptDisk = false
    /// USB devices from the first start (#33, `VMConfig.usbPassthrough`). A Debian VM on Apple
    /// silicon also gets the generic kernel at first boot (`GuestUSBKernel`): the cloud one has no USB.
    public var usbPassthrough = false

    public init(
        name: VMName, baseImage: URL, cpuCount: Int, memoryBytes: UInt64, diskBytes: UInt64,
        publicKey: String, profile: ProvisioningProfile = .empty, sshPublicKeyPath: String? = nil,
        pendingProvisioning: PendingProvisioning? = nil, distribution: LinuxDistribution = .debian13
    ) {
        self.name = name
        self.baseImage = baseImage
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.diskBytes = diskBytes
        self.publicKey = publicKey
        self.profile = profile
        self.sshPublicKeyPath = sshPublicKeyPath
        self.pendingProvisioning = pendingProvisioning
        self.distribution = distribution
    }
}

/// Creates complete Linux VM bundles; on any failure the partial bundle is removed. A new VM is
/// on the controlled network (`VMConfig.controlledNetwork`) with its distribution's base list
/// (`EgressPolicy.base(for:)`) as its `egress.json`. The base image is a raw disk (cloned) or a qcow2
/// (Ubuntu's cloud images: converted with `Qcow2Image`, sparse); either way the VM's disk is
/// then grown to `diskBytes`.
public struct VMFactory: Sendable {
    private let paths: NidoPaths
    private let runner: ProcessRunner
    private let host: HostPlatform
    private let diskKeys: DiskKeyStore
    private let diskImages: DiskImageTool

    /// `diskKeys` and `diskImages`: where an encrypted disk's passphrase goes and what makes the
    /// image (the Keychain and `diskutil` unless a test gives fakes).
    public init(
        paths: NidoPaths, runner: ProcessRunner, host: HostPlatform = .current,
        diskKeys: DiskKeyStore = KeychainDiskKeyStore(), diskImages: DiskImageTool? = nil
    ) {
        self.paths = paths
        self.runner = runner
        self.host = host
        self.diskKeys = diskKeys
        self.diskImages = diskImages ?? SystemDiskImageTool(runner: runner)
    }

    /// `isCancelled` stops the qcow2 conversion (the longest part); the bundle is then removed.
    public func createLinux(
        _ r: LinuxVMRequest, isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> VMBundle {
        try ResourceLimits.validate(cpuCount: r.cpuCount, memoryBytes: r.memoryBytes)
        let key = try CloudInitSeed.validatePublicKey(r.publicKey)

        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: r.baseImage.path),  // lstat
            (attrs[.type] as? FileAttributeType) == .typeRegular,
            let fileSize = (attrs[.size] as? NSNumber)?.uint64Value
        else { throw NidoError.notFound(r.baseImage.path) }
        let isQcow2 = Qcow2Image.isQcow2(r.baseImage)
        let imageSize = isQcow2 ? try Qcow2Image.virtualSize(of: r.baseImage) : fileSize
        try ResourceLimits.validateDisk(diskBytes: r.diskBytes, imageBytes: imageSize)

        var config = VMConfig(
            id: UUID(), name: r.name, guest: .linux, cpuCount: r.cpuCount,
            memoryBytes: r.memoryBytes, diskBytes: r.diskBytes,
            macAddress: VZMACAddress.randomLocallyAdministered().string, clipboardSharing: false,
            guestMountsSharedFolders: true, guestRegistersRosetta: host.supportsRosetta,
            provisioning: r.profile == .empty ? nil : r.profile,
            guestToolsVersion: r.profile.guestTools ? GuestToolsPayload.version : nil,
            sshPublicKeyPath: r.sshPublicKeyPath, pendingProvisioning: r.pendingProvisioning,
            controlledNetwork: true, distribution: r.distribution,
            // The seed below turns them off (`aptQuiet`, `quietUbuntu`).
            backgroundRequestsOff: true,
            architecture: host.architecture)
        if r.encryptDisk { config.diskFormat = .encryptedASIF }
        config.usbPassthrough = r.usbPassthrough
        let bundle: VMBundle
        if r.privateNetwork {
            // The address is taken once the bundle that holds it exists: under the lock, no
            // other VM can be given it meanwhile.
            try paths.ensureRoot()
            bundle = try PrivateNetwork.withAllocationLock(paths: paths) {
                config.privateNetwork = try PrivateNetwork.allocate(paths: paths, excluding: config.id)
                return try VMBundle.create(config: config, paths: paths)
            }
        } else {
            bundle = try VMBundle.create(config: config, paths: paths)
        }
        do {
            // Before the first boot: cloud-init's packages come through the relay.
            try EgressPolicyStore.save(EgressPolicy.base(for: r.distribution, architecture: host.architecture), bundle: bundle)
            // An encrypted disk is filled from a raw copy made the same way, next to it.
            let rawDisk = r.encryptDisk ? bundle.url.appendingPathComponent("disk.raw.part") : bundle.diskURL
            if isQcow2 {
                try Qcow2Image.convert(r.baseImage, toRaw: rawDisk, isCancelled: isCancelled)
                try growDisk(rawDisk, to: r.diskBytes)
            } else {
                try cloneDisk(from: r.baseImage, to: rawDisk, size: r.diskBytes)
            }
            if r.encryptDisk {
                try makeEncryptedDisk(bundle, vm: config.id, bytes: r.diskBytes, contents: rawDisk)
                try fm.removeItem(at: rawDisk)
            }

            _ = try VZEFIVariableStore(creatingVariableStoreAt: bundle.nvramURL)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bundle.nvramURL.path)

            try VZGenericMachineIdentifier().dataRepresentation.write(
                to: bundle.machineIdentifierURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bundle.machineIdentifierURL.path)

            try CloudInitSeed.buildISO(
                at: bundle.seedURL,
                userData: CloudInitSeed.userData(
                    username: "nido", publicKey: key, profile: r.profile, pinnedTimeServer: true,
                    timeClient: r.distribution.timeClient, quietUbuntu: r.distribution.isUbuntu,
                    aptQuiet: !r.distribution.isFedora, rosetta: host.supportsRosetta,
                    fedora: r.distribution.isFedora,
                    usbKernel: r.usbPassthrough && r.distribution == .debian13 && host.architecture == .arm64),
                metaData: CloudInitSeed.metaData(instanceID: config.id, hostname: r.name),
                networkConfig: CloudInitSeed.networkConfig(
                    macAddress: config.macAddress, privateNetwork: config.privateNetwork),
                runner: runner)
        } catch {
            try? bundle.remove()
            if r.encryptDisk { try? diskKeys.delete(vm: config.id) }
            throw error
        }
        return bundle
    }

    /// The encrypted `disk.img` of a new VM (#17): a passphrase in the Keychain under `vm`, an
    /// empty AES-256 ASIF image of `bytes`, then, when given, the data of the raw image
    /// `contents` copied into it through the attached device. The device is detached before
    /// returning, also on failure (the caller removes the bundle and the Keychain item).
    private func makeEncryptedDisk(_ bundle: VMBundle, vm: UUID, bytes: UInt64, contents: URL?) throws {
        let passphrase = try DiskPassphrase.generate()
        try diskKeys.save(passphrase, vm: vm)
        try diskImages.createEncrypted(at: bundle.diskURL, bytes: bytes, passphrase: passphrase)
        guard let contents else { return }
        let device = try diskImages.attach(bundle.diskURL, passphrase: passphrase)
        do {
            try DiskRangeCopy.copy(from: contents, toNode: diskImages.rawNode(device))
        } catch {
            try? diskImages.detach(device)
            throw error
        }
        try diskImages.detach(device)
    }

    /// `nido create --iso`: a Linux VM that boots an installer ISO (`InstallerMedia`) from an
    /// empty sparse disk. No cloud-init seed, no SSH key, no Guest Tools: the user installs the
    /// system. On the controlled network with nothing allowed (`EgressPolicy.empty`), like every
    /// new VM offline by default; `nido net allow` opens what the installer needs. On any failure
    /// the partial bundle is removed.
    public func createLinuxFromISO(_ r: ISOVMRequest) throws -> VMBundle {
        try ResourceLimits.validate(cpuCount: r.cpuCount, memoryBytes: r.memoryBytes)
        let iso = try InstallerMedia.resolve(r.iso)
        var config = VMConfig(
            id: UUID(), name: r.name, guest: .linux, cpuCount: r.cpuCount,
            memoryBytes: r.memoryBytes, diskBytes: r.diskBytes,
            macAddress: VZMACAddress.randomLocallyAdministered().string, clipboardSharing: false,
            controlledNetwork: true, architecture: host.architecture, installerISOPath: iso.path)
        if r.encryptDisk { config.diskFormat = .encryptedASIF }
        let bundle = try VMBundle.create(config: config, paths: paths)
        let fm = FileManager.default
        do {
            try EgressPolicyStore.save(.empty, bundle: bundle)
            if r.encryptDisk {
                try makeEncryptedDisk(bundle, vm: config.id, bytes: r.diskBytes, contents: nil)
            } else {
                try Data().write(to: bundle.diskURL, options: .withoutOverwriting)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bundle.diskURL.path)
                try growDisk(bundle.diskURL, to: r.diskBytes)
            }

            _ = try VZEFIVariableStore(creatingVariableStoreAt: bundle.nvramURL)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bundle.nvramURL.path)

            try VZGenericMachineIdentifier().dataRepresentation.write(
                to: bundle.machineIdentifierURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bundle.machineIdentifierURL.path)
        } catch {
            try? bundle.remove()
            if r.encryptDisk { try? diskKeys.delete(vm: config.id) }
            throw error
        }
        return bundle
    }

    /// Same as `createLinux`, run off the caller's actor (cloning and the ISO build can take a while).
    @concurrent
    /// Cancelling the calling task stops a qcow2 conversion between batches of clusters.
    public func createLinuxAsync(_ r: LinuxVMRequest) async throws -> VMBundle {
        let cancelled = CancelFlag()
        return try await withTaskCancellationHandler {
            try createLinux(r, isCancelled: { cancelled.isSet })
        } onCancel: {
            cancelled.set()
        }
    }

    private func cloneDisk(from source: URL, to dest: URL, size: UInt64) throws {
        let fm = FileManager.default
        if clonefile(source.path, dest.path, 0) != 0 {
            try? fm.removeItem(at: dest)
            try fm.copyItem(at: source, to: dest)
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
        try growDisk(dest, to: size)
    }

    private func growDisk(_ disk: URL, to size: UInt64) throws {
        let handle = try FileHandle(forWritingTo: disk)
        defer { try? handle.close() }
        try handle.truncate(atOffset: size)
    }
}

/// Set once from a task's cancellation handler, read from the conversion's worker threads.
private final class CancelFlag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}
