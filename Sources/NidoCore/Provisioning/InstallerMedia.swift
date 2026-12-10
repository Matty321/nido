// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation

/// The installer ISO of a Linux VM made with `nido create --iso` (`VMConfig.installerISOPath`).
/// Nido only reads it: the VM sees it as a read-only USB drive (`LinuxConfigurationBuilder`),
/// it is never copied into the bundle, changed or moved.
public enum InstallerMedia {
    /// The ISO's real path (links resolved): it must be an existing regular file, otherwise
    /// `.notFound(<path as given>)`.
    public static func resolve(_ url: URL) throws -> URL {
        guard let real = realpath(url.path, nil) else { throw NidoError.notFound(url.path) }
        defer { free(real) }
        let path = String(cString: real)
        guard isRegularFile(path) else { throw NidoError.notFound(url.path) }
        return URL(fileURLWithPath: path)
    }

    /// Whether the recorded `path` can be attached now: a regular file, not a link (checked with
    /// `lstat`, the path was resolved when the VM was created).
    public static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// Detaches the installer (#10): `installerISO` goes, `fromISO` stays, so the VM keeps
    /// starting from its disk without a seed. `.noInstallerISO` when there is none.
    public static func detach(_ config: inout VMConfig) throws(NidoError) {
        guard config.installerISOPath != nil else { throw .noInstallerISO(config.name.rawValue) }
        config.installerISOPath = nil
        config.madeFromISO = true
    }

    /// A suspended VM keeps its ISO: its saved state was taken with the drive attached, and
    /// dropping it would throw away an installation in progress (`.installerISOSuspended`).
    public static func checkNotSuspended(_ bundle: VMBundle, _ config: VMConfig) throws(NidoError) {
        if bundle.hasSuspendedState(config) { throw .installerISOSuspended(config.name.rawValue) }
    }
}

/// Parameters for `VMFactory.createLinuxFromISO`.
public struct ISOVMRequest: Sendable {
    public var name: VMName
    public var iso: URL
    public var cpuCount: Int
    public var memoryBytes: UInt64
    public var diskBytes: UInt64
    /// An encrypted disk (#17, `VMConfig.diskFormat`), empty like the raw one.
    public var encryptDisk = false

    public init(name: VMName, iso: URL, cpuCount: Int, memoryBytes: UInt64, diskBytes: UInt64) {
        self.name = name
        self.iso = iso
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.diskBytes = diskBytes
    }
}
