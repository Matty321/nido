// SPDX-License-Identifier: Apache-2.0
import Foundation
import Synchronization
import Testing
import Virtualization
@testable import NidoCore

private let validKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOO97YvP4YWGQwUFq+UeOnyDKkD29RZ8VdmeuGgPzeS6"
private let mib: UInt64 = 1024 * 1024

private struct SeedRunner: ProcessRunner {
    func run(executable: URL, arguments: [String]) throws -> ProcessResult {
        if arguments.count > 6 {
            FileManager.default.createFile(
                atPath: arguments[6], contents: Data("iso".utf8), attributes: [.posixPermissions: 0o644])
        }
        return ProcessResult(status: 0, stdout: Data(), stderr: Data())
    }
}

/// `diskutil` and `hdiutil` without disks: an "image" is a plain file, its "device" another plain
/// file in `nodes`, and every call is recorded.
private final class FakeDiskImages: DiskImageTool {
    struct State {
        var created: [URL: DiskPassphrase] = [:]
        var attached: [String: URL] = [:]
        var detached: [String] = []
        var leftover: String?
        var nextDevice = 900
        var attachFails = false
        /// What each image holds while detached: written into its node at attach, read back at detach.
        var contents: [URL: Data] = [:]
        /// How many attaches succeeded.
        var attaches = 0
    }
    let nodes: URL
    let state = Mutex(State())

    init(nodes: URL) throws {
        self.nodes = nodes
        try FileManager.default.createDirectory(at: nodes, withIntermediateDirectories: true)
    }

    func createEncrypted(at url: URL, bytes: UInt64, passphrase: DiskPassphrase) throws {
        FileManager.default.createFile(atPath: url.path, contents: Data("encrcdsa".utf8), attributes: [.posixPermissions: 0o600])
        state.withLock { $0.created[url] = passphrase }
    }

    func attach(_ url: URL, passphrase: DiskPassphrase) throws -> String {
        let device = try state.withLock { s -> String in
            guard !s.attachFails else { throw NidoError.diskImageFailed("fake attach failure") }
            guard s.created[url] == nil || s.created[url] == passphrase else { throw NidoError.diskImageFailed("wrong passphrase") }
            let device = "/dev/disk\(s.nextDevice)"
            s.nextDevice += 1
            s.attached[device] = url
            s.attaches += 1
            return device
        }
        let data = state.withLock { $0.contents[url] }
        FileManager.default.createFile(atPath: rawNode(device), contents: data)
        return device
    }

    func attachedDevice(of url: URL) throws -> String? { state.withLock { $0.leftover } }

    func detach(_ device: String) throws {
        let data = try? Data(contentsOf: URL(fileURLWithPath: rawNode(device)))
        state.withLock {
            $0.detached.append(device)
            if let url = $0.attached[device], let data { $0.contents[url] = data }
            $0.attached[device] = nil
            if $0.leftover == device { $0.leftover = nil }
        }
    }

    func rawNode(_ device: String) -> String {
        nodes.appendingPathComponent(device.replacingOccurrences(of: "/dev/", with: "r")).path
    }
}

/// Says yes or no, and counts the questions.
private final class FakeOwner: OwnerAuthenticator {
    let answer: Bool
    let asked = Mutex(0)
    init(_ answer: Bool) { self.answer = answer }
    func authenticate(reason: String) async -> Bool {
        asked.withLock { $0 += 1 }
        return answer
    }
}

private struct Env {
    let tmp: URL
    let paths: NidoPaths
    let image: URL
    let keys = MemoryDiskKeyStore()
    let images: FakeDiskImages

    init() throws {
        // Not in the temp directory: the builder's tests can't share /private.
        tmp = URL(fileURLWithPath: "/Users/Shared", isDirectory: true)
            .appendingPathComponent("nido-tests-enc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        paths = NidoPaths(root: tmp.appendingPathComponent("VMs"))
        image = tmp.appendingPathComponent("base.img")
        // A sparse base image with data at its start and 2 MiB in.
        FileManager.default.createFile(atPath: image.path, contents: nil)
        let handle = try FileHandle(forWritingTo: image)
        try handle.write(contentsOf: Data(repeating: 0xAB, count: 5000))
        try handle.seek(toOffset: 2 * mib)
        try handle.write(contentsOf: Data(repeating: 0xCD, count: 100))
        try handle.truncate(atOffset: 3 * mib)
        try handle.close()
        images = try FakeDiskImages(nodes: tmp.appendingPathComponent("nodes"))
    }

    var factory: VMFactory { VMFactory(paths: paths, runner: SystemProcessRunner(), diskKeys: keys, diskImages: images) }
    var source: EncryptedDiskSource { EncryptedDiskSource(keys: keys, images: images) }
    func conversion(fault: (@Sendable (DiskConversion.Step) throws -> Void)? = nil) -> DiskConversion {
        var conversion = DiskConversion(keys: keys, images: images)
        conversion.fault = fault
        return conversion
    }

    var cloner: VMCloner {
        var environment = VMCloner.Environment()
        environment.diskImages = images
        return VMCloner(
            paths: paths, runner: SystemProcessRunner(), passwords: MemoryGuestPasswordStore(), diskKeys: keys,
            environment: environment)
    }

    func id(_ name: String) throws -> UUID { try VMBundle.open(try VMName(name), paths: paths).readConfig().id }

    func request(_ name: String = "vm1", encrypt: Bool = true) throws -> LinuxVMRequest {
        var r = LinuxVMRequest(
            name: try VMName(name), baseImage: image, cpuCount: 2, memoryBytes: 2048 * mib,
            diskBytes: 4 * mib, publicKey: validKey)
        r.encryptDisk = encrypt
        return r
    }

    func cleanup() { try? FileManager.default.removeItem(at: tmp) }
}

@Suite(.italian) struct EncryptedDiskTests {
    @Test func passphrasesAreRandomBase64URL() throws {
        let a = try DiskPassphrase.generate()
        let b = try DiskPassphrase.generate()
        #expect(a != b)
        #expect(a.value.count == 43)
        #expect(a.value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        #expect(DiskPassphrase("") == nil && DiskPassphrase("a\nb") == nil)
    }

    /// The node ends up with the source's bytes, holes as zeros. Whether a hole is skipped depends
    /// on what the file system reports (APFS reports a small fresh file as data throughout).
    @Test func rangeCopyGivesTheNodeTheSourceBytes() throws {
        let env = try Env()
        defer { env.cleanup() }
        let node = env.tmp.appendingPathComponent("node")
        FileManager.default.createFile(atPath: node.path, contents: nil)

        try DiskRangeCopy.copy(from: env.image, toNode: node.path)

        let copied = try Data(contentsOf: node)
        let source = try Data(contentsOf: env.image)
        // Zeros are skipped, so the node may end before the source: what's missing reads as zeros.
        #expect(copied + Data(count: source.count - copied.count) == source)
    }

    /// Chunks of zeros are not written: a new image reads as zeros there and stays small.
    @Test func rangeCopySkipsChunksOfZeros() throws {
        let env = try Env()
        defer { env.cleanup() }
        let node = env.tmp.appendingPathComponent("node")
        let marker = Data(repeating: 0x77, count: 16)
        FileManager.default.createFile(atPath: node.path, contents: nil)
        let handle = try FileHandle(forWritingTo: node)
        try handle.seek(toOffset: mib)
        try handle.write(contentsOf: marker)
        try handle.close()

        try DiskRangeCopy.copy(from: env.image, toNode: node.path)

        let copied = try Data(contentsOf: node)
        #expect(copied.prefix(5000) == Data(repeating: 0xAB, count: 5000))
        #expect(copied[Int(2 * mib)..<Int(2 * mib) + 100] == Data(repeating: 0xCD, count: 100))
        #expect(copied[Int(mib)..<Int(mib) + 16] == marker)
    }

    @Test func hdiutilInfoFindsTheImageOfThisUser() throws {
        let image = URL(fileURLWithPath: "/Users/Shared/x/VMs/web.nidovm/disk.img")
        let plist: [String: Any] = ["images": [
            ["image-path": "/elsewhere/other.dmg", "owner-uid": 501,
             "system-entities": [["dev-entry": "/dev/disk5"]]],
            ["image-path": image.path, "owner-uid": 501,
             "system-entities": [["dev-entry": "/dev/disk11s1"], ["dev-entry": "/dev/disk11"]]],
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        #expect(SystemDiskImageTool.attachedDevice(of: image, inInfo: data, uid: 501) == "/dev/disk11")
        #expect(SystemDiskImageTool.attachedDevice(of: image, inInfo: data, uid: 502) == nil)
        #expect(SystemDiskImageTool.wholeDisk(in: "Attaching…\n/dev/disk11\n") == "/dev/disk11")
        #expect(SystemDiskImageTool.wholeDisk(in: "/dev/disk11s1\n") == nil)
        #expect(SystemDiskImageTool.wholeDisk(
            in: "/dev/disk11          \tGUID_partition_scheme\n/dev/disk11s1       \tLinux Filesystem\n") == "/dev/disk11")
        #expect(DiskNode.raw("/dev/disk11") == "/dev/rdisk11")
    }

    @Test func configKeyIsWrittenOnlyForAnEncryptedDiskAndUnknownFormatsStayEncrypted() throws {
        let env = try Env()
        defer { env.cleanup() }
        let plain = try env.factory.createLinux(try env.request("plain", encrypt: false))
        let plainJSON = try String(contentsOf: plain.configURL, encoding: .utf8)
        #expect(!plainJSON.contains("diskFormat"))
        #expect(try !plain.readConfig().hasEncryptedDisk)

        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: plain.configURL)) as! [String: Any]
        json["diskFormat"] = "something-newer"
        let decoded = try JSONDecoder().decode(VMConfig.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.hasEncryptedDisk && decoded.diskFormat == nil && decoded.diskFormatID == "something-newer")
        #expect(try String(decoding: decoded.encoded(), as: UTF8.self).contains("something-newer"))
    }

    @Test func createsAnEncryptedDiskFilledFromTheBaseImage() throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request())
        let config = try bundle.readConfig()
        #expect(config.diskFormat == .encryptedASIF)
        let passphrase = try #require(try env.keys.read(vm: config.id))
        #expect(env.images.state.withLock { $0.created[bundle.diskURL] } == passphrase)
        // The base image's data went through the attached device, which was detached again.
        let state = env.images.state.withLock { $0 }
        #expect(state.attached.isEmpty && state.detached == ["/dev/disk900"])
        let node = try Data(contentsOf: URL(fileURLWithPath: env.images.rawNode("/dev/disk900")))
        #expect(node.prefix(5000) == Data(repeating: 0xAB, count: 5000))
        // No raw copy left in the bundle, and the passphrase is nowhere in it.
        #expect(!FileManager.default.fileExists(atPath: bundle.url.appendingPathComponent("disk.raw.part").path))
        for file in try FileManager.default.contentsOfDirectory(atPath: bundle.url.path) {
            var isDirectory: ObjCBool = false
            let url = bundle.url.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            #expect(try Data(contentsOf: url).range(of: Data(passphrase.value.utf8)) == nil)
        }
    }

    @Test func aFailedCreationLeavesNoBundleAndNoPassphrase() throws {
        let env = try Env()
        defer { env.cleanup() }
        env.images.state.withLock { $0.attachFails = true }
        #expect(throws: NidoError.self) { try env.factory.createLinux(try env.request()) }
        #expect((try? VMBundle.open(try VMName("vm1"), paths: env.paths)) == nil)
        #expect(env.keys.count == 0)
    }

    @Test func anEncryptedISOVMGetsAnEmptyEncryptedDisk() throws {
        let env = try Env()
        defer { env.cleanup() }
        let iso = env.tmp.appendingPathComponent("installer.iso")
        try Data(count: 4096).write(to: iso)
        var request = ISOVMRequest(name: try VMName("iso"), iso: iso, cpuCount: 2, memoryBytes: 2048 * mib, diskBytes: 4 * mib)
        request.encryptDisk = true
        let bundle = try env.factory.createLinuxFromISO(request)
        let config = try bundle.readConfig()
        #expect(config.diskFormat == .encryptedASIF)
        #expect(try env.keys.read(vm: config.id) != nil)
        #expect(env.images.state.withLock { $0.detached.isEmpty && $0.created[bundle.diskURL] != nil })
    }

    @Test func startAttachesWithTheStoredPassphraseAfterDetachingALeftover() throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request())
        env.images.state.withLock { $0.leftover = "/dev/disk42" }
        let disk = try env.source.attach(bundle: bundle, config: try bundle.readConfig())
        #expect(env.images.state.withLock { $0.detached } == ["/dev/disk900", "/dev/disk42"])
        #expect(disk.device == "/dev/disk901")
        disk.detach()
        disk.detach()
        #expect(env.images.state.withLock { $0.detached.filter { $0 == "/dev/disk901" }.count } == 1)
    }

    /// The flush is the disk ioctl: on something that isn't a disk it fails, after a detach it is
    /// nothing.
    @Test func synchronizeIsTheDiskIoctlAndNothingOnceDetached() throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request())
        let disk = try env.source.attach(bundle: bundle, config: try bundle.readConfig())
        #expect(AttachedEncryptedDisk.synchronizeCache == 0x2000_6416)
        #expect(throws: NidoError.self) { try disk.synchronize() }  // a plain file: ENOTTY
        disk.detach()
        try disk.synchronize()
    }

    @Test func startWithoutThePassphraseOrWithAnUnknownFormatIsRefused() throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request())
        let config = try bundle.readConfig()
        try env.keys.delete(vm: config.id)
        #expect(throws: NidoError.diskKeyMissing("vm1")) { try env.source.attach(bundle: bundle, config: config) }

        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: bundle.configURL)) as! [String: Any]
        json["diskFormat"] = "something-newer"
        let newer = try JSONDecoder().decode(VMConfig.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(throws: NidoError.unknownDiskFormat("vm1", "something-newer")) {
            try env.source.attach(bundle: bundle, config: newer)
        }
        #expect(env.images.state.withLock { $0.attached.isEmpty })
    }

    @Test func aBuildFailureAfterTheAttachDetachesTheDisk() throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request())
        let config = try bundle.updateConfig { $0.controlledNetwork = false; $0.macAddress = "not a MAC" }
        let log = env.tmp.appendingPathComponent("console.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let console = try FileHandle(forWritingTo: log)
        defer { try? console.close() }
        #expect(throws: NidoError.self) {
            try LinuxConfigurationBuilder.make(bundle: bundle, config: config, console: console, disks: env.source)
        }
        #expect(env.images.state.withLock { $0.attached.isEmpty && $0.detached.contains("/dev/disk901") })
    }

    @Test func deletingTheVMDeletesItsPassphrase() throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request())
        let id = try bundle.readConfig().id
        try VMControl.deleteVM(
            try VMName("vm1"), paths: env.paths, owner: .cli, passwords: MemoryGuestPasswordStore(), diskKeys: env.keys)
        #expect(try env.keys.read(vm: id) == nil)
    }

    /// Shared key (#20): `clonefile` of the image, the same passphrase in the clone's own Keychain
    /// item; deleting either VM leaves the other's item.
    @Test func aCloneWithTheSharedKeyHasItsOwnKeychainItem() async throws {
        let env = try Env()
        defer { env.cleanup() }
        _ = try env.factory.createLinux(try env.request())
        let clone = try await env.cloner.clone(try VMName("vm1"), as: try VMName("copy"), owner: .cli)
        let config = try clone.readConfig()
        #expect(config.diskFormat == .encryptedASIF)
        let source = try env.id("vm1")
        let sourceKey = try #require(try env.keys.read(vm: source))
        #expect(try env.keys.read(vm: config.id) == sourceKey)
        #expect(try Data(contentsOf: clone.diskURL) == Data("encrcdsa".utf8))
        #expect(env.images.state.withLock { $0.created[clone.diskURL] == nil && $0.attached.isEmpty })

        try VMControl.deleteVM(
            try VMName("vm1"), paths: env.paths, owner: .cli, passwords: MemoryGuestPasswordStore(), diskKeys: env.keys)
        #expect(try env.keys.read(vm: config.id) == sourceKey)
        try VMControl.deleteVM(
            try VMName("copy"), paths: env.paths, owner: .cli, passwords: MemoryGuestPasswordStore(), diskKeys: env.keys)
        #expect(env.keys.count == 0)
    }

    /// New key (#20): a new encrypted image under a new passphrase, filled from the source's
    /// device; both images detached again.
    @Test func aCloneWithANewKeyIsAFullCopyUnderItsOwnPassphrase() async throws {
        let env = try Env()
        defer { env.cleanup() }
        _ = try env.factory.createLinux(try env.request())
        let clone = try await env.cloner.clone(try VMName("vm1"), as: try VMName("copy"), owner: .cli, diskKey: .new)
        let config = try clone.readConfig()
        let sourceKey = try #require(try env.keys.read(vm: try env.id("vm1")))
        let cloneKey = try #require(try env.keys.read(vm: config.id))
        #expect(cloneKey != sourceKey)
        let state = env.images.state.withLock { $0 }
        // Made in the clone's temporary directory, renamed with it.
        let made = try #require(state.created.first { $0.value == cloneKey }?.key)
        #expect(made.lastPathComponent == "disk.img" && made.path.contains(".copy.cloning-"))
        #expect(state.attached.isEmpty)
        let copied = try #require(state.contents[made])
        #expect(copied.prefix(5000) == Data(repeating: 0xAB, count: 5000))
        #expect(copied[Int(2 * mib)..<Int(2 * mib) + 100] == Data(repeating: 0xCD, count: 100))
    }

    /// A VM made from an encrypted template is encrypted too, with either choice.
    @Test func aVMFromAnEncryptedTemplateIsEncrypted() async throws {
        let env = try Env()
        defer { env.cleanup() }
        let template = try env.factory.createLinux(try env.request("tpl"))
        _ = try template.updateConfig { $0.isTemplate = true }
        let key = env.tmp.appendingPathComponent("key.pub")
        try Data(validKey.utf8).write(to: key)
        let made = try await env.cloner.createFromTemplate(
            try VMName("tpl"), as: try VMName("made"), sshKeyPath: key, owner: .cli, diskKey: .new)
        let config = try made.readConfig()
        #expect(config.diskFormat == .encryptedASIF)
        #expect(try env.keys.read(vm: config.id) != nil)
        #expect(try env.keys.read(vm: config.id) != env.keys.read(vm: try env.id("tpl")))
    }

    @Test func aFailedCloneLeavesNoKeychainItemAndNoAttachedImage() async throws {
        let env = try Env()
        defer { env.cleanup() }
        _ = try env.factory.createLinux(try env.request())
        env.images.state.withLock { $0.attachFails = true }
        await #expect(throws: NidoError.self) {
            _ = try await env.cloner.clone(try VMName("vm1"), as: try VMName("copy"), owner: .cli, diskKey: .new)
        }
        #expect(env.keys.count == 1)
        #expect(env.images.state.withLock { $0.attached.isEmpty })
        #expect(try FileManager.default.contentsOfDirectory(atPath: env.paths.root.path).filter { $0.contains("copy") }.isEmpty)
    }

    /// An image left attached by a crash may hold writes its file doesn't have: it is detached
    /// before the copy. Without the passphrase nothing is copied.
    @Test func aCloneDetachesALeftoverAndNeedsThePassphrase() async throws {
        let env = try Env()
        defer { env.cleanup() }
        _ = try env.factory.createLinux(try env.request())
        env.images.state.withLock { $0.leftover = "/dev/disk42" }
        _ = try await env.cloner.clone(try VMName("vm1"), as: try VMName("copy"), owner: .cli)
        #expect(env.images.state.withLock { $0.detached.contains("/dev/disk42") })

        try env.keys.delete(vm: try env.id("vm1"))
        await #expect(throws: NidoError.diskKeyMissing("vm1")) {
            _ = try await env.cloner.clone(try VMName("vm1"), as: try VMName("copy2"), owner: .cli)
        }
    }

    @Test func aNewKeyForAPlainDiskIsRefused() async throws {
        let env = try Env()
        defer { env.cleanup() }
        _ = try env.factory.createLinux(try env.request(encrypt: false))
        await #expect(throws: NidoError.noEncryptedDisk("vm1")) {
            _ = try await env.cloner.clone(try VMName("vm1"), as: try VMName("copy"), owner: .cli, diskKey: .new)
        }
    }

    // MARK: Moving an encrypted VM (#21)

    /// The passphrase is given only after the owner confirms; nothing is asked when there is
    /// nothing to show.
    @Test func thePassphraseIsShownOnlyAfterTheOwnerConfirms() async throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request())
        let config = try bundle.readConfig()
        let stored = try #require(try env.keys.read(vm: config.id))

        let refuses = FakeOwner(false)
        await #expect(throws: NidoError.diskKeyAuthenticationFailed) {
            _ = try await DiskKeyTransfer.reveal(config: config, keys: env.keys, owner: refuses)
        }
        let confirms = FakeOwner(true)
        #expect(try await DiskKeyTransfer.reveal(config: config, keys: env.keys, owner: confirms) == stored)
        #expect(confirms.asked.withLock { $0 } == 1)

        try env.keys.delete(vm: config.id)
        let unasked = FakeOwner(true)
        await #expect(throws: NidoError.diskKeyMissing("vm1")) {
            _ = try await DiskKeyTransfer.reveal(config: config, keys: env.keys, owner: unasked)
        }
        let plain = try env.factory.createLinux(try env.request("plain", encrypt: false)).readConfig()
        await #expect(throws: NidoError.noEncryptedDisk("plain")) {
            _ = try await DiskKeyTransfer.reveal(config: plain, keys: env.keys, owner: unasked)
        }
        #expect(unasked.asked.withLock { $0 } == 0)
    }

    /// A moved bundle: its passphrase is entered once, checked by opening the image, then kept in
    /// the Keychain. A wrong one is not kept; one already stored is never replaced.
    @Test func anEnteredPassphraseIsCheckedThenKept() async throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request())
        let config = try bundle.readConfig()
        let right = try #require(try env.keys.read(vm: config.id))
        try env.keys.delete(vm: config.id)
        let transfer = DiskKeyTransfer(keys: env.keys, images: env.images)

        #expect(throws: NidoError.diskPassphraseRejected("vm1")) {
            try transfer.importPassphrase("not-the-one", bundle: bundle, owner: .cli)
        }
        #expect(try env.keys.read(vm: config.id) == nil)
        #expect(throws: NidoError.diskPassphraseRejected("vm1")) {
            try transfer.importPassphrase("", bundle: bundle, owner: .cli)
        }

        try transfer.importPassphrase(right.value + "\n", bundle: bundle, owner: .cli)
        #expect(try env.keys.read(vm: config.id) == right)
        #expect(env.images.state.withLock { $0.attached.isEmpty })
        #expect(throws: NidoError.diskKeyAlreadyStored("vm1")) {
            try transfer.importPassphrase(right.value, bundle: bundle, owner: .cli)
        }
        // Opens at start now.
        let disk = try env.source.attach(bundle: bundle, config: config)
        disk.detach()
    }

    @Test func aPassphraseIsNotEnteredWhileTheVMRuns() async throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request())
        let config = try bundle.readConfig()
        let right = try #require(try env.keys.read(vm: config.id))
        try env.keys.delete(vm: config.id)
        let lock = try BundleLock.acquire(bundle, owner: .app)
        defer { lock.release() }
        #expect(throws: NidoError.vmMustBeStopped("vm1")) {
            try DiskKeyTransfer(keys: env.keys, images: env.images)
                .importPassphrase(right.value, bundle: bundle, owner: .cli)
        }
    }

    // MARK: Converting an existing VM (#22)

    /// The plain disk goes through the attached device into a new encrypted image, which takes
    /// its place; the plain file is gone and the config names the format.
    @Test func aStoppedVMIsConvertedAndItsPlainDiskRemoved() async throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request(encrypt: false))
        try await env.conversion().encrypt(bundle: bundle, owner: .cli)

        let config = try bundle.readConfig()
        #expect(config.diskFormat == .encryptedASIF)
        let key = try #require(try env.keys.read(vm: config.id))
        #expect(try Data(contentsOf: bundle.diskURL) == Data("encrcdsa".utf8))
        let state = env.images.state.withLock { $0 }
        let made = try #require(state.created.first { $0.value == key }?.key)
        #expect(made.lastPathComponent == DiskConversion.encryptingName)
        #expect(try #require(state.contents[made]).prefix(5000) == Data(repeating: 0xAB, count: 5000))
        #expect(state.attached.isEmpty)
        for name in [DiskConversion.encryptingName, DiskConversion.plainName] {
            #expect(!FileManager.default.fileExists(atPath: bundle.url.appendingPathComponent(name).path))
        }
    }

    @Test func aRunningOrSuspendedVMIsNotConverted() async throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request(encrypt: false))
        do {
            let lock = try BundleLock.acquire(bundle, owner: .app)
            defer { lock.release() }
            await #expect(throws: NidoError.vmMustBeStopped("vm1")) {
                try await env.conversion().encrypt(bundle: bundle, owner: .cli)
            }
        }
        try Data("saved".utf8).write(to: bundle.stateURL)
        _ = try bundle.updateConfig { $0.suspendedConfigHash = $0.stateHash() }
        await #expect(throws: NidoError.encryptDiskSuspended("vm1")) {
            try await env.conversion().encrypt(bundle: bundle, owner: .cli)
        }
        #expect(try !bundle.readConfig().hasEncryptedDisk && env.keys.count == 0)
    }

    /// Snapshots hold the disk unencrypted: they must go first. An encrypted disk isn't
    /// converted again.
    @Test func snapshotsAndAnEncryptedDiskAreRefused() async throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request(encrypt: false))
        _ = try await SnapshotStore(bundle: bundle).create(name: "before", owner: .cli, session: nil)
        await #expect(throws: NidoError.encryptDiskHasSnapshots("vm1", "1")) {
            try await env.conversion().encrypt(bundle: bundle, owner: .cli)
        }
        let encrypted = try env.factory.createLinux(try env.request("enc"))
        await #expect(throws: NidoError.diskAlreadyEncrypted("enc")) {
            try await env.conversion().encrypt(bundle: encrypted, owner: .cli)
        }
    }

    /// A failure before the swap leaves the plain disk as it was, with no key and no new image.
    @Test func aFailedConversionLeavesThePlainDisk() async throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request(encrypt: false))
        let before = try Data(contentsOf: bundle.diskURL)
        env.images.state.withLock { $0.attachFails = true }
        await #expect(throws: NidoError.self) { try await env.conversion().encrypt(bundle: bundle, owner: .cli) }
        #expect(try Data(contentsOf: bundle.diskURL) == before)
        #expect(try env.keys.count == 0 && !bundle.readConfig().hasEncryptedDisk)
        #expect(!FileManager.default.fileExists(atPath: bundle.url.appendingPathComponent(DiskConversion.encryptingName).path))
    }

    /// A crash at any step before the config is written: the next use puts the plain disk back
    /// and forgets the new key. After it: the next use finishes the conversion.
    @Test(arguments: [
        DiskConversion.Step.imageFilled, .keySaved, .plainMoved, .encryptedInPlace, .configWritten,
    ])
    func anInterruptedConversionIsRecovered(_ step: DiskConversion.Step) async throws {
        let env = try Env()
        defer { env.cleanup() }
        let bundle = try env.factory.createLinux(try env.request(encrypt: false))
        let before = try Data(contentsOf: bundle.diskURL)
        let id = try bundle.readConfig().id
        let conversion = env.conversion(fault: { if $0 == step { throw DiskConversion.SimulatedCrash() } })
        await #expect(throws: DiskConversion.SimulatedCrash.self) { try await conversion.encrypt(bundle: bundle, owner: .cli) }

        DiskConversion.recoverInterrupted(bundle: bundle, keys: env.keys)
        for name in [DiskConversion.encryptingName, DiskConversion.plainName] {
            #expect(!FileManager.default.fileExists(atPath: bundle.url.appendingPathComponent(name).path))
        }
        if step == .configWritten {
            #expect(try bundle.readConfig().diskFormat == .encryptedASIF)
            #expect(try Data(contentsOf: bundle.diskURL) == Data("encrcdsa".utf8))
            #expect(try env.keys.read(vm: id) != nil)
        } else {
            #expect(try !bundle.readConfig().hasEncryptedDisk)
            #expect(try Data(contentsOf: bundle.diskURL) == before)
            #expect(try env.keys.read(vm: id) == nil)
        }
    }
}
