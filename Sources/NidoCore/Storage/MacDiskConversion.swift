// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation

/// Makes and attaches plain ASIF images (#27): what `MacDiskConversion` needs of diskutil.
public protocol ASIFImageTool: Sendable {
    /// A new, empty ASIF image of exactly `bytes`, mode 0600.
    func createASIF(at url: URL, bytes: UInt64) throws
    /// Attaches the image without mounting anything; returns its whole-disk node (`/dev/diskN`).
    func attach(_ url: URL) throws -> String
    func detach(_ device: String) throws
    /// The raw node the copy writes to (`/dev/rdiskN`).
    func rawNode(_ device: String) -> String
}

extension SystemDiskImageTool: ASIFImageTool {
    public func createASIF(at url: URL, bytes: UInt64) throws {
        let result = try runner.run(
            executable: Self.diskutil,
            arguments: ["image", "create", "blank", "--format", "ASIF", "--size", String(bytes), "--fs", "None", url.path],
            stdin: nil, timeout: 120, maxOutput: 64 << 10)
        guard result.status == 0 else { throw NidoError.diskImageFailed(Self.reason(result)) }
        try MachineFileCopy.protect(url)
    }

    public func attach(_ url: URL) throws -> String {
        let result = try runner.run(
            executable: Self.diskutil, arguments: ["image", "attach", "--noMount", "--nobrowse", url.path],
            stdin: nil, timeout: 60, maxOutput: 64 << 10)
        guard result.status == 0 else { throw NidoError.diskImageFailed(Self.reason(result)) }
        if let device = Self.wholeDisk(in: String(decoding: result.stdout, as: UTF8.self)) { return device }
        if let device = try attachedDevice(of: url) { return device }
        throw NidoError.diskImageFailed(L10n.string("no device in diskutil’s answer"))
    }
}

/// Converts the raw disk of a stopped macOS VM to ASIF (#27), so it stays small when copied off
/// APFS (an archive, another volume). New macOS VMs have ASIF since 0.11; Virtualization reads
/// both, and nothing in `config.json` says which: the image's first bytes do (`shdw`).
///
/// Under the bundle lock, in the bundle:
/// 1. `disk.converting`: a new ASIF image of exactly the raw disk's size, filled from `disk.img`
///    through its attached device (data ranges only, chunks of zeros skipped), then detached;
/// 2. `disk.img` is renamed `disk.raw`;
/// 3. `disk.converting` is renamed `disk.img`;
/// 4. `disk.raw` is removed.
///
/// A failure before step 2 removes the new image: the raw disk never moved. A crash is handled at
/// the next use (`recoverInterrupted`, from `SnapshotStore.recoverInterruptedOperations`): before
/// step 3 the raw disk is put back; after it, only the cleanup is left. Snapshots keep their raw
/// copies: a restore brings back a raw disk, which Virtualization reads as before.
public struct MacDiskConversion: Sendable {
    public static let convertingName = "disk.converting"
    public static let rawName = "disk.raw"

    /// The points where the tests stop a conversion as a crash would.
    public enum Step: Sendable, Equatable {
        case imageFilled, rawMoved, asifInPlace
    }

    let images: any ASIFImageTool
    var fault: (@Sendable (Step) throws -> Void)?

    public init(images: any ASIFImageTool) {
        self.images = images
    }

    public static var system: MacDiskConversion {
        MacDiskConversion(images: SystemDiskImageTool(runner: SystemProcessRunner()))
    }

    /// Whether the file at `url` is an ASIF image (magic `shdw`).
    public static func isASIF(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: 4) == Data("shdw".utf8)
    }

    /// Converts `bundle`'s disk. Refused before any work: a running VM (`.vmMustBeStopped`), a
    /// Linux guest (`.convertDiskNeedsMac`), a disk already ASIF (`.diskAlreadyASIF`), a suspended
    /// VM (`.convertDiskSuspended`), too little space (`.insufficientSpace`).
    @concurrent
    public func convert(bundle: VMBundle, owner: LockOwner) async throws {
        let name = bundle.displayName
        let lock: BundleLock
        do {
            lock = try await BundleLock.acquireAsync(bundle, owner: owner)
        } catch NidoError.alreadyRunning {
            throw NidoError.vmMustBeStopped(name)
        }
        defer { lock.release() }
        Self.recoverInterrupted(bundle: bundle)
        try SnapshotStore(bundle: bundle).recoverBeforeUse()

        let config = try bundle.readConfig()
        guard config.guest == .macos else { throw NidoError.convertDiskNeedsMac(name) }
        try bundle.verifyInnerFiles(for: config.guest)
        guard try !Self.isASIF(bundle.diskURL) else { throw NidoError.diskAlreadyASIF(name) }
        guard !bundle.hasSuspendedState(config) else { throw NidoError.convertDiskSuspended(name) }
        let needed = SnapshotStore.spaceMargin + (try MachineFileCopy.allocatedSize(bundle.diskURL))
        let available = try SnapshotStore.volumeAvailableCapacity(bundle.url)
        guard available >= needed else { throw NidoError.insufficientSpace(needed: needed, available: available) }
        let size = try FileManager.default.attributesOfItem(atPath: bundle.diskURL.path)[.size] as? NSNumber
        guard let bytes = size?.uint64Value, bytes > 0 else { throw NidoError.diskImageFailed(bundle.diskURL.lastPathComponent) }

        let converting = bundle.url.appendingPathComponent(Self.convertingName)
        let raw = bundle.url.appendingPathComponent(Self.rawName)
        do {
            try images.createASIF(at: converting, bytes: bytes)
            let device = try images.attach(converting)
            do {
                try DiskRangeCopy.copy(from: bundle.diskURL, toNode: images.rawNode(device))
            } catch {
                try? images.detach(device)
                throw error
            }
            try images.detach(device)
            try fault?(.imageFilled)
        } catch let crash as DiskConversion.SimulatedCrash {
            throw crash
        } catch {
            try? FileManager.default.removeItem(at: converting)
            throw error
        }

        do {
            try Self.rename(bundle.diskURL, to: raw)
            try fault?(.rawMoved)
            try Self.rename(converting, to: bundle.diskURL)
            try fault?(.asifInPlace)
        } catch let crash as DiskConversion.SimulatedCrash {
            throw crash
        } catch {
            Self.recoverInterrupted(bundle: bundle)
            throw error
        }
        try? FileManager.default.removeItem(at: raw)
        try? SnapshotStore.syncDirectoryNow(bundle.url)
    }

    /// Finishes or rolls back a conversion stopped by a crash. The caller holds the bundle lock.
    /// Best effort: never throws. Nothing to do when neither `disk.converting` nor `disk.raw` is
    /// there.
    public static func recoverInterrupted(bundle: VMBundle) {
        let fm = FileManager.default
        let converting = bundle.url.appendingPathComponent(convertingName)
        let raw = bundle.url.appendingPathComponent(rawName)
        let hasRaw = entryExists(raw)
        guard hasRaw || entryExists(converting) else { return }
        if hasRaw {
            if entryExists(bundle.diskURL) {
                // Step 3 happened: `disk.img` is the full ASIF copy; only the cleanup was left.
                guard (try? isASIF(bundle.diskURL)) == true else { return }
                try? fm.removeItem(at: raw)
                try? fm.removeItem(at: converting)
                try? SnapshotStore.syncDirectoryNow(bundle.url)
                return
            }
            // Step 2 happened, not step 3: the raw disk goes back.
            guard (try? rename(raw, to: bundle.diskURL)) != nil else { return }
        }
        try? fm.removeItem(at: converting)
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
