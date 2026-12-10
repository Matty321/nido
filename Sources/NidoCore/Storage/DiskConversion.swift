// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation

/// Gives a stopped Linux VM an encrypted disk (#22): its plain `disk.img` is copied into a new
/// encrypted image, which then takes its place.
///
/// Under the bundle lock, in the bundle:
/// 1. `disk.encrypting`: a new encrypted image under a new passphrase, filled from `disk.img`
///    through its attached device (data ranges only), then detached;
/// 2. the passphrase is saved in the Keychain;
/// 3. `disk.img` is renamed `disk.plain`, then `disk.encrypting` is renamed `disk.img`;
/// 4. `config.json` gets `diskFormat`;
/// 5. `disk.plain` is removed.
///
/// A failure before step 3 removes the new image and the key: the plain disk never moved. A
/// crash anywhere is handled at the next use (`recoverInterrupted`, from
/// `SnapshotStore.recoverInterruptedOperations`): with the config written the conversion is
/// finished, otherwise it is rolled back and the plain disk is put back.
public struct DiskConversion: Sendable {
    public static let encryptingName = "disk.encrypting"
    public static let plainName = "disk.plain"

    /// The points where the tests stop a conversion as a crash would.
    public enum Step: Sendable, Equatable {
        case imageFilled, keySaved, plainMoved, encryptedInPlace, configWritten
    }

    /// Thrown by a test's `fault` to stop the conversion where it is, without any cleanup.
    public struct SimulatedCrash: Error {
        public init() {}
    }

    let keys: any DiskKeyStore
    let images: any DiskImageTool
    var fault: (@Sendable (Step) throws -> Void)?

    public init(keys: any DiskKeyStore, images: any DiskImageTool) {
        self.keys = keys
        self.images = images
    }

    public static var system: DiskConversion {
        DiskConversion(keys: KeychainDiskKeyStore(), images: SystemDiskImageTool(runner: SystemProcessRunner()))
    }

    /// Converts `bundle`'s disk. Refused before any work: a running VM (`.vmMustBeStopped`), a
    /// macOS guest (`.encryptDiskNeedsLinux`), a disk already encrypted (`.diskAlreadyEncrypted`),
    /// a suspended VM (`.encryptDiskSuspended`: its saved state was taken with the plain disk),
    /// snapshots (`.encryptDiskHasSnapshots`: they hold the disk unencrypted), too little space
    /// (`.insufficientSpace`).
    @concurrent
    public func encrypt(bundle: VMBundle, owner: LockOwner) async throws {
        let name = bundle.displayName
        let lock: BundleLock
        do {
            lock = try await BundleLock.acquireAsync(bundle, owner: owner)
        } catch NidoError.alreadyRunning {
            throw NidoError.vmMustBeStopped(name)
        }
        defer { lock.release() }
        Self.recoverInterrupted(bundle: bundle, keys: keys)
        try SnapshotStore(bundle: bundle).recoverBeforeUse()

        let config = try bundle.readConfig()
        guard config.guest == .linux else { throw NidoError.encryptDiskNeedsLinux(name) }
        guard !config.hasEncryptedDisk else { throw NidoError.diskAlreadyEncrypted(name) }
        guard !bundle.hasSuspendedState(config) else { throw NidoError.encryptDiskSuspended(name) }
        let snapshots = try SnapshotStore(bundle: bundle).list().count
        guard snapshots == 0 else { throw NidoError.encryptDiskHasSnapshots(name, String(snapshots)) }
        try bundle.verifyInnerFiles(for: config.guest)
        let needed = SnapshotStore.spaceMargin + (try MachineFileCopy.allocatedSize(bundle.diskURL))
        let available = try SnapshotStore.volumeAvailableCapacity(bundle.url)
        guard available >= needed else { throw NidoError.insufficientSpace(needed: needed, available: available) }

        let encrypting = bundle.url.appendingPathComponent(Self.encryptingName)
        let plain = bundle.url.appendingPathComponent(Self.plainName)
        let passphrase = try DiskPassphrase.generate()
        var keySaved = false
        do {
            try images.createEncrypted(at: encrypting, bytes: config.diskBytes, passphrase: passphrase)
            let device = try images.attach(encrypting, passphrase: passphrase)
            do {
                try DiskRangeCopy.copy(from: bundle.diskURL, toNode: images.rawNode(device))
            } catch {
                try? images.detach(device)
                throw error
            }
            try images.detach(device)
            try fault?(.imageFilled)
            try keys.save(passphrase, vm: config.id)
            keySaved = true
            try fault?(.keySaved)
        } catch let crash as SimulatedCrash {
            throw crash
        } catch {
            try? FileManager.default.removeItem(at: encrypting)
            if keySaved { try? keys.delete(vm: config.id) }
            throw error
        }

        do {
            try Self.rename(bundle.diskURL, to: plain)
            try fault?(.plainMoved)
            try Self.rename(encrypting, to: bundle.diskURL)
            try fault?(.encryptedInPlace)
            _ = try bundle.updateConfig { $0.diskFormat = .encryptedASIF }
            try fault?(.configWritten)
        } catch let crash as SimulatedCrash {
            throw crash
        } catch {
            Self.recoverInterrupted(bundle: bundle, keys: keys)
            throw error
        }
        try? FileManager.default.removeItem(at: plain)
        try? SnapshotStore.syncDirectoryNow(bundle.url)
    }

    /// Finishes or rolls back a conversion stopped by a crash. The caller holds the bundle lock.
    /// Best effort: never throws. Nothing to do when neither `disk.encrypting` nor `disk.plain`
    /// is there.
    public static func recoverInterrupted(bundle: VMBundle, keys: any DiskKeyStore) {
        let fm = FileManager.default
        let encrypting = bundle.url.appendingPathComponent(encryptingName)
        let plain = bundle.url.appendingPathComponent(plainName)
        let hasPlain = entryExists(plain)
        guard hasPlain || entryExists(encrypting) else { return }
        // Without a readable config nothing can tell which file is which: leave them all.
        guard let config = try? bundle.readConfig() else { return }
        if config.hasEncryptedDisk {
            // Step 4 happened: only the cleanup was left.
            try? fm.removeItem(at: plain)
            try? fm.removeItem(at: encrypting)
            return
        }
        if hasPlain {
            // Step 3 began: `disk.img`, if there, is the encrypted copy.
            if entryExists(bundle.diskURL) {
                guard (try? fm.removeItem(at: bundle.diskURL)) != nil else { return }
            }
            guard (try? rename(plain, to: bundle.diskURL)) != nil else { return }
        }
        try? fm.removeItem(at: encrypting)
        try? keys.delete(vm: config.id)
        try? SnapshotStore.syncDirectoryNow(bundle.url)
    }

    private static func rename(_ source: URL, to target: URL) throws {
        guard Darwin.rename(source.path, target.path) == 0 else {
            throw NidoError.diskImageFailed("\(source.lastPathComponent): \(String(cString: strerror(errno)))")
        }
    }

    private static func entryExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }
}
