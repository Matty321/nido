// SPDX-License-Identifier: Apache-2.0
import Foundation
import Security
import Synchronization

/// The encrypted disk of a Linux VM (#17, design in docs/DISK-ENCRYPTION.md, option B2): an
/// AES-256 ASIF image in place of the raw `disk.img`, opened with a random passphrase that lives
/// in the login Keychain under the VM's `id`. Nido attaches the image itself (`diskutil image
/// attach --stdinpass --noMount`) and gives Virtualization the attached device as a block device;
/// Virtualization never opens the encrypted file (it would ask for the passphrase in a dialog).

/// A random passphrase for one VM's disk: 32 bytes from `SecRandomCopyBytes`, base64url without
/// padding (43 characters). Never written to the bundle.
public struct DiskPassphrase: Sendable, Equatable {
    public let value: String

    /// Nil for a value no generated passphrase can have (empty, too long, a line break): the
    /// passphrase goes to `diskutil` on stdin, ended by a line break.
    public init?(_ value: String) {
        guard !value.isEmpty, value.utf8.count <= 256, !value.contains(where: \.isNewline) else { return nil }
        self.value = value
    }

    public static func generate() throws -> DiskPassphrase {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw DiskKeyStoreError.keychain(status) }
        let text = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return DiskPassphrase(text)!
    }
}

public enum DiskKeyStoreError: Error, Equatable, Sendable, LocalizedError {
    case keychain(OSStatus)
    /// The stored item is no passphrase Nido can use.
    case unusableItem

    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            return GuestPasswordStoreError.keychainDescription(
                status, systemMessage: SecCopyErrorMessageString(status, nil) as String?)
        case .unusableItem:
            return L10n.string("The passphrase stored for this VM’s encrypted disk can’t be used")
        }
    }
}

/// Where the passphrases of encrypted disks are kept, one per VM `id`.
public protocol DiskKeyStore: Sendable {
    func read(vm: UUID) throws -> DiskPassphrase?
    func save(_ passphrase: DiskPassphrase, vm: UUID) throws
    func delete(vm: UUID) throws
}

/// The login Keychain: generic passwords, one service for all VMs and the VM id as account,
/// accessible only while the Mac is unlocked and never migrated to another device (moving a VM
/// to another Mac is #21).
public struct KeychainDiskKeyStore: DiskKeyStore {
    public static let defaultService = "io.gitlab.pichierri.Nido.disk-key"

    public let service: String

    /// `service` other than the default is for tests only.
    public init(service: String = KeychainDiskKeyStore.defaultService) {
        self.service = service
    }

    private func itemQuery(_ vm: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: vm.uuidString,
        ]
    }

    public func read(vm: UUID) throws -> DiskPassphrase? {
        var query = itemQuery(vm)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw DiskKeyStoreError.keychain(status) }
        guard let data = result as? Data, let text = String(validating: data, as: UTF8.self),
            let passphrase = DiskPassphrase(text)
        else { throw DiskKeyStoreError.unusableItem }
        return passphrase
    }

    public func save(_ passphrase: DiskPassphrase, vm: UUID) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(passphrase.value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updated = SecItemUpdate(itemQuery(vm) as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw DiskKeyStoreError.keychain(updated) }
        var add = itemQuery(vm)
        add.merge(attributes) { _, new in new }
        add[kSecAttrLabel as String] = "Nido VM disk"
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw DiskKeyStoreError.keychain(status) }
    }

    public func delete(vm: UUID) throws {
        let status = SecItemDelete(itemQuery(vm) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DiskKeyStoreError.keychain(status)
        }
    }
}

/// An in-memory store: the fake for tests.
public final class MemoryDiskKeyStore: DiskKeyStore {
    private let items = Mutex<[UUID: DiskPassphrase]>([:])

    public init() {}

    public func read(vm: UUID) throws -> DiskPassphrase? { items.withLock { $0[vm] } }
    public func save(_ passphrase: DiskPassphrase, vm: UUID) throws { items.withLock { $0[vm] = passphrase } }
    public func delete(vm: UUID) throws { _ = items.withLock { $0.removeValue(forKey: vm) } }
    public var count: Int { items.withLock { $0.count } }
}

/// Creates, attaches and detaches encrypted images. The system one runs `diskutil` and `hdiutil`;
/// tests use a fake.
public protocol DiskImageTool: Sendable {
    /// A new, empty AES-256 ASIF image of `bytes`, mode 0600.
    func createEncrypted(at url: URL, bytes: UInt64, passphrase: DiskPassphrase) throws
    /// Attaches the image without mounting anything; returns its whole-disk node (`/dev/diskN`).
    func attach(_ url: URL, passphrase: DiskPassphrase) throws -> String
    /// The node of `url` when this user has it attached already (a start that crashed), else nil.
    func attachedDevice(of url: URL) throws -> String?
    func detach(_ device: String) throws
    /// The raw node Virtualization and the copy open for `device` (`/dev/rdiskN`).
    func rawNode(_ device: String) -> String
}

extension DiskImageTool {
    public func rawNode(_ device: String) -> String { DiskNode.raw(device) }
}

public enum DiskNode {
    /// `/dev/diskN` → `/dev/rdiskN`: the raw node, which Virtualization and the copy open.
    public static func raw(_ device: String) -> String {
        device.replacingOccurrences(of: "/dev/disk", with: "/dev/rdisk")
    }

    static func isWholeDisk(_ text: String) -> Bool {
        text.wholeMatch(of: /\/dev\/disk[0-9]+/) != nil
    }
}

/// `diskutil image` (DiskImages2, which knows ASIF) and `hdiutil info` (which lists attached
/// images with their paths). Never `diskutil image info` on an encrypted image: it asks for the
/// passphrase in a dialog.
public struct SystemDiskImageTool: DiskImageTool {
    let runner: ProcessRunner
    static let diskutil = URL(fileURLWithPath: "/usr/sbin/diskutil")
    static let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")

    public init(runner: ProcessRunner) {
        self.runner = runner
    }

    public func createEncrypted(at url: URL, bytes: UInt64, passphrase: DiskPassphrase) throws {
        let result = try runner.run(
            executable: Self.diskutil,
            arguments: ["image", "create", "blank", "--encrypt", "--stdinpass", "--format", "ASIF",
                        "--size", String(bytes), "--fs", "None", url.path],
            stdin: Data((passphrase.value + "\n").utf8), timeout: 120, maxOutput: 64 << 10)
        guard result.status == 0 else { throw NidoError.diskImageFailed(Self.reason(result)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func attach(_ url: URL, passphrase: DiskPassphrase) throws -> String {
        let result = try runner.run(
            executable: Self.diskutil,
            arguments: ["image", "attach", "--stdinpass", "--noMount", "--nobrowse", url.path],
            stdin: Data((passphrase.value + "\n").utf8), timeout: 60, maxOutput: 64 << 10)
        guard result.status == 0 else { throw NidoError.diskImageFailed(Self.reason(result)) }
        // The answer lists the whole disk first; if it can't be read, the image is attached all
        // the same: find it in `hdiutil info` rather than leave it attached.
        if let device = Self.wholeDisk(in: String(decoding: result.stdout, as: UTF8.self)) { return device }
        if let device = try attachedDevice(of: url) { return device }
        throw NidoError.diskImageFailed(L10n.string("no device in diskutil’s answer"))
    }

    public func attachedDevice(of url: URL) throws -> String? {
        let result = try runner.run(
            executable: Self.hdiutil, arguments: ["info", "-plist"], stdin: nil, timeout: 30, maxOutput: 4 << 20)
        guard result.status == 0 else { throw NidoError.diskImageFailed(Self.reason(result)) }
        return Self.attachedDevice(of: url, inInfo: result.stdout, uid: getuid())
    }

    public func detach(_ device: String) throws {
        guard DiskNode.isWholeDisk(device) else { throw NidoError.diskImageFailed(device) }
        var result = try runner.run(
            executable: Self.hdiutil, arguments: ["detach", device], stdin: nil, timeout: 60, maxOutput: 64 << 10)
        if result.status != 0 {
            // The machine is gone: nothing of Nido uses the node any more.
            result = try runner.run(
                executable: Self.hdiutil, arguments: ["detach", "-force", device], stdin: nil, timeout: 60,
                maxOutput: 64 << 10)
        }
        guard result.status == 0 else { throw NidoError.diskImageFailed(Self.reason(result)) }
    }

    /// The whole disk in `diskutil image attach`'s output: the first field of a line, alone
    /// (an empty image) or followed by the partition scheme (`/dev/disk11  GUID_partition_scheme`).
    static func wholeDisk(in output: String) -> String? {
        output.split(whereSeparator: \.isNewline)
            .compactMap { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) }
            .first(where: DiskNode.isWholeDisk)
    }

    /// In `hdiutil info -plist`: the whole-disk node of the image at `url`'s real path, attached
    /// by `uid`.
    static func attachedDevice(of url: URL, inInfo plist: Data, uid: uid_t) -> String? {
        guard let info = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
            let images = info["images"] as? [[String: Any]]
        else { return nil }
        let wanted = url.resolvingSymlinksInPath().standardizedFileURL.path
        for image in images {
            guard let path = image["image-path"] as? String,
                URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path == wanted
            else { continue }
            if let owner = image["owner-uid"] as? Int, owner != Int(uid) { continue }
            let entities = image["system-entities"] as? [[String: Any]] ?? []
            if let node = entities.compactMap({ $0["dev-entry"] as? String }).first(where: DiskNode.isWholeDisk) {
                return node
            }
        }
        return nil
    }

    static func reason(_ result: ProcessResult) -> String {
        let text = (result.stderr.isEmpty ? String(decoding: result.stdout, as: UTF8.self) : String(decoding: result.stderr, as: UTF8.self))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? L10n.string("exit status \(String(result.status))") : String(text.prefix(300))
    }
}

/// How a clone of an encrypted VM gets its disk key (#20).
public enum DiskKeyChoice: Sendable, Equatable {
    /// `clonefile` of the image, fast: the clone keeps the source's passphrase (and data key),
    /// in its own Keychain item.
    case shared
    /// A new image under a new passphrase, filled from the source's device: a full copy.
    case new
}

/// Copies the data of a sparse raw image into an attached device, range by range
/// (`SEEK_DATA`/`SEEK_HOLE`): the holes stay unwritten, so the encrypted image stays as sparse as
/// the base image. Offsets and lengths are rounded to `alignment` (the raw node takes whole
/// sectors); the part past the end of the source reads as zeros. A chunk of zeros is not written
/// either (the file system may report a hole as data): the node is a new image, which reads as
/// zeros where nothing was written, and stays small.
public enum DiskRangeCopy {
    public static let alignment: Int64 = 4096
    static let chunk = 1 << 20

    public static func copy(from source: URL, toNode node: String) throws {
        let input = open(source.path, O_RDONLY)
        guard input >= 0 else { throw NidoError.diskImageFailed(String(cString: strerror(errno))) }
        defer { close(input) }
        let output = open(node, O_WRONLY)
        guard output >= 0 else { throw NidoError.diskImageFailed("\(node): \(String(cString: strerror(errno)))") }
        defer { close(output) }

        var info = stat()
        guard fstat(input, &info) == 0 else { throw NidoError.diskImageFailed(String(cString: strerror(errno))) }
        let size = Int64(info.st_size)
        let roundedSize = (size + alignment - 1) / alignment * alignment
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: Int(alignment))
        defer { buffer.deallocate() }

        var position: Int64 = 0
        while position < size {
            let dataStart = lseek(input, off_t(position), SEEK_DATA)
            if dataStart < 0 {
                if errno == ENXIO { break }  // only a hole until the end
                throw NidoError.diskImageFailed(String(cString: strerror(errno)))
            }
            var holeStart = Int64(lseek(input, dataStart, SEEK_HOLE))
            if holeStart < 0 { holeStart = size }
            let start = Int64(dataStart) / alignment * alignment
            let end = min((holeStart + alignment - 1) / alignment * alignment, roundedSize)
            try copyRange(input, output, node: node, buffer: buffer, from: start, to: end)
            position = max(end, position + 1)
        }
        guard fsync(output) == 0 else { throw NidoError.diskImageFailed(String(cString: strerror(errno))) }
    }

    /// Copies the first `length` bytes of the device `source` into the device `node` (a clone
    /// with a new key, #20). A device has no holes to skip: everything is read, chunks of zeros
    /// aren't written.
    public static func copy(fromNode source: String, length: Int64, toNode node: String) throws {
        let input = open(source, O_RDONLY)
        guard input >= 0 else { throw NidoError.diskImageFailed("\(source): \(String(cString: strerror(errno)))") }
        defer { close(input) }
        let output = open(node, O_WRONLY)
        guard output >= 0 else { throw NidoError.diskImageFailed("\(node): \(String(cString: strerror(errno)))") }
        defer { close(output) }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: Int(alignment))
        defer { buffer.deallocate() }
        try copyRange(input, output, node: node, buffer: buffer, from: 0, to: length / alignment * alignment)
        guard fsync(output) == 0 else { throw NidoError.diskImageFailed(String(cString: strerror(errno))) }
    }

    /// `[start, end)` of `input` into `output` by chunks; a short read leaves the rest of the
    /// chunk as zeros, and a chunk of zeros isn't written.
    private static func copyRange(
        _ input: Int32, _ output: Int32, node: String, buffer: UnsafeMutableRawPointer, from start: Int64, to end: Int64
    ) throws {
        var offset = start
        while offset < end {
            let length = Int(min(Int64(chunk), end - offset))
            memset(buffer, 0, length)
            guard pread(input, buffer, length, off_t(offset)) >= 0 else {
                throw NidoError.diskImageFailed(String(cString: strerror(errno)))
            }
            if isZero(buffer, length) {
                offset += Int64(length)
                continue
            }
            var written = 0
            while written < length {
                let n = pwrite(output, buffer + written, length - written, off_t(offset) + off_t(written))
                guard n > 0 else { throw NidoError.diskImageFailed("\(node): \(String(cString: strerror(errno)))") }
                written += n
            }
            offset += Int64(length)
        }
    }

    /// Whether the first `length` bytes are all zero (`length` is a multiple of 8: of `alignment`).
    static func isZero(_ buffer: UnsafeMutableRawPointer, _ length: Int) -> Bool {
        let words = UnsafeBufferPointer(start: buffer.assumingMemoryBound(to: UInt64.self), count: length / 8)
        return words.allSatisfy { $0 == 0 }
    }
}

/// What opens encrypted disks at start: the Keychain and `diskutil`, or fakes in tests.
public struct EncryptedDiskSource: Sendable {
    public var keys: DiskKeyStore
    public var images: DiskImageTool

    public init(keys: DiskKeyStore, images: DiskImageTool) {
        self.keys = keys
        self.images = images
    }

    public static var system: EncryptedDiskSource {
        EncryptedDiskSource(keys: KeychainDiskKeyStore(), images: SystemDiskImageTool(runner: SystemProcessRunner()))
    }

    /// Attaches `bundle`'s encrypted disk and opens its raw node read-write. The caller holds the
    /// bundle lock, so an image of this bundle already attached is left over from a start that
    /// crashed: it is detached first. A format this Nido doesn't know is refused; so is a VM whose
    /// passphrase isn't in the Keychain.
    public func attach(bundle: VMBundle, config: VMConfig) throws -> AttachedEncryptedDisk {
        guard config.diskFormat == .encryptedASIF else {
            throw NidoError.unknownDiskFormat(bundle.displayName, config.diskFormatID ?? "")
        }
        guard let passphrase = try keys.read(vm: config.id) else {
            throw NidoError.diskKeyMissing(bundle.displayName)
        }
        if let leftover = try images.attachedDevice(of: bundle.diskURL) {
            try images.detach(leftover)
        }
        let device = try images.attach(bundle.diskURL, passphrase: passphrase)
        guard let handle = FileHandle(forUpdatingAtPath: images.rawNode(device)) else {
            try? images.detach(device)
            throw NidoError.diskImageFailed(L10n.string("\(images.rawNode(device)) can’t be opened"))
        }
        return AttachedEncryptedDisk(device: device, handle: handle, images: images)
    }
}

/// An encrypted disk attached for one run of a VM: its node, open for Virtualization. Detached
/// once (later calls do nothing); a failed detach is left to the next start, which finds it.
public final class AttachedEncryptedDisk: Sendable {
    public let device: String
    public let handle: FileHandle
    private let images: DiskImageTool
    private let detached = Mutex(false)

    init(device: String, handle: FileHandle, images: DiskImageTool) {
        self.device = device
        self.handle = handle
        self.images = images
    }

    public var isDetached: Bool { detached.withLock { $0 } }

    /// `DKIOCSYNCHRONIZECACHE` (`_IO('d', 22)`): the disk-image driver writes what it holds into
    /// the image file. `fsync` and `F_FULLFSYNC` on the raw node don't (experiment in
    /// DISK-ENCRYPTION.md, #19).
    static let synchronizeCache: UInt = 0x2000_6416

    /// Pushes the writes acknowledged so far into the image file.
    public func synchronize() throws {
        guard !isDetached else { return }
        guard ioctl(handle.fileDescriptor, Self.synchronizeCache) == 0 else {
            throw NidoError.diskImageFailed(String(cString: strerror(errno)))
        }
    }

    public func detach() {
        let first = detached.withLock { done in
            defer { done = true }
            return !done
        }
        guard first else { return }
        try? handle.close()
        try? images.detach(device)
    }
}

/// Moving an encrypted VM to another Mac or account (#21): its passphrase shown once to the Mac's
/// owner, and entered again where the bundle lands.
public struct DiskKeyTransfer: Sendable {
    let keys: any DiskKeyStore
    let images: any DiskImageTool

    public init(keys: any DiskKeyStore, images: any DiskImageTool) {
        self.keys = keys
        self.images = images
    }

    public static var system: DiskKeyTransfer {
        DiskKeyTransfer(keys: KeychainDiskKeyStore(), images: SystemDiskImageTool(runner: SystemProcessRunner()))
    }

    /// The stored passphrase of `config`'s disk, after the owner confirmed (Touch ID or the Mac
    /// password). Nothing is asked when there is nothing to show: `.noEncryptedDisk`,
    /// `.diskKeyMissing`. Refused: `.diskKeyAuthenticationFailed`.
    public static func reveal(
        config: VMConfig, keys: any DiskKeyStore, owner: any OwnerAuthenticator
    ) async throws -> DiskPassphrase {
        let name = config.name.rawValue
        guard config.hasEncryptedDisk else { throw NidoError.noEncryptedDisk(name) }
        guard let passphrase = try keys.read(vm: config.id) else { throw NidoError.diskKeyMissing(name) }
        let reason = L10n.string("show the passphrase of \(name)’s encrypted disk")
        guard await owner.authenticate(reason: reason) else { throw NidoError.diskKeyAuthenticationFailed }
        return passphrase
    }

    /// Stores `text` (surrounding whitespace ignored) as the passphrase of `bundle`'s disk, once
    /// it opened the image: under the bundle lock, so only while the VM is stopped
    /// (`.vmMustBeStopped`). A passphrase already stored is never replaced
    /// (`.diskKeyAlreadyStored`); one that doesn't open the disk is not kept
    /// (`.diskPassphraseRejected`).
    public func importPassphrase(_ text: String, bundle: VMBundle, owner: LockOwner) throws {
        let config = try bundle.readConfig()
        let name = bundle.displayName
        guard config.hasEncryptedDisk else { throw NidoError.noEncryptedDisk(name) }
        guard config.diskFormat == .encryptedASIF else {
            throw NidoError.unknownDiskFormat(name, config.diskFormatID ?? "")
        }
        guard try keys.read(vm: config.id) == nil else { throw NidoError.diskKeyAlreadyStored(name) }
        guard let passphrase = DiskPassphrase(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw NidoError.diskPassphraseRejected(name)
        }
        let lock: BundleLock
        do {
            lock = try BundleLock.acquire(bundle, owner: owner)
        } catch NidoError.alreadyRunning {
            throw NidoError.vmMustBeStopped(name)
        }
        defer { lock.release() }
        if let leftover = try images.attachedDevice(of: bundle.diskURL) { try images.detach(leftover) }
        let device: String
        do {
            device = try images.attach(bundle.diskURL, passphrase: passphrase)
        } catch {
            throw NidoError.diskPassphraseRejected(name)
        }
        try images.detach(device)
        try keys.save(passphrase, vm: config.id)
    }
}
