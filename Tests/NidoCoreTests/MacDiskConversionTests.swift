// SPDX-License-Identifier: Apache-2.0
import Foundation
import Synchronization
import Testing
@testable import NidoCore

/// ASIF images without diskutil: each image is a file starting with `shdw`; its device is a plain
/// file whose contents are kept per image between attaches.
private final class FakeASIF: ASIFImageTool, @unchecked Sendable {
    struct State {
        var created: [URL: UInt64] = [:]
        var attached: [String: URL] = [:]
        var contents: [URL: Data] = [:]
        var next = 700
        var attachFails = false
    }
    let nodes: URL
    let state = Mutex(State())

    init(nodes: URL) throws {
        self.nodes = nodes
        try FileManager.default.createDirectory(at: nodes, withIntermediateDirectories: true)
    }

    func createASIF(at url: URL, bytes: UInt64) throws {
        FileManager.default.createFile(atPath: url.path, contents: Data("shdw".utf8) + Data(count: 60), attributes: [.posixPermissions: 0o600])
        state.withLock { $0.created[url] = bytes }
    }

    func attach(_ url: URL) throws -> String {
        let device = try state.withLock { s -> String in
            guard !s.attachFails else { throw NidoError.diskImageFailed("fake attach failure") }
            let device = "/dev/disk\(s.next)"
            s.next += 1
            s.attached[device] = url
            return device
        }
        FileManager.default.createFile(atPath: rawNode(device), contents: Data())
        return device
    }

    func detach(_ device: String) throws {
        let data = (try? Data(contentsOf: URL(fileURLWithPath: rawNode(device)))) ?? Data()
        state.withLock {
            if let url = $0.attached.removeValue(forKey: device) { $0.contents[url] = data }
        }
    }

    func rawNode(_ device: String) -> String {
        nodes.appendingPathComponent(device.replacingOccurrences(of: "/dev/", with: "r")).path
    }
}

@Suite struct MacDiskConversionTests {
    private struct Env {
        let root: URL
        let paths: NidoPaths
        let bundle: VMBundle
        let images: FakeASIF
        let original: Data

        init(guest: GuestOS = .macos, diskData: Data? = nil) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("nido-asif-\(UUID().uuidString)")
            paths = NidoPaths(root: root.appendingPathComponent("VMs"))
            try paths.ensureRoot()
            let config = VMConfig(
                id: UUID(), name: try VMName("mac"), guest: guest, cpuCount: 4, memoryBytes: 8 << 30,
                diskBytes: 64 << 20, macAddress: "02:00:00:00:00:01")
            bundle = try VMBundle.create(config: config, paths: paths)
            var data = diskData ?? Data(count: 64 << 20)
            if diskData == nil {
                data.replaceSubrange(0..<8, with: Data("EFI PART".utf8))
                data.replaceSubrange((40 << 20)..<((40 << 20) + 5), with: Data("hello".utf8))
            }
            original = data
            try data.write(to: bundle.diskURL)
            for url in [bundle.auxiliaryStorageURL, bundle.hardwareModelURL, bundle.machineIdentifierURL, bundle.nvramURL] {
                FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o600])
            }
            FileManager.default.createFile(atPath: bundle.seedURL.path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o600])
            images = try FakeASIF(nodes: root.appendingPathComponent("nodes"))
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }

        var converting: URL { bundle.url.appendingPathComponent(MacDiskConversion.convertingName) }
        var raw: URL { bundle.url.appendingPathComponent(MacDiskConversion.rawName) }
        func conversion() -> MacDiskConversion { MacDiskConversion(images: images) }
    }

    /// The raw disk becomes an ASIF image of the same size holding the same bytes; nothing is
    /// left beside it and the image is detached.
    @Test func convertsARawDisk() async throws {
        let env = try Env()
        defer { env.cleanup() }
        #expect(try !MacDiskConversion.isASIF(env.bundle.diskURL))
        try await env.conversion().convert(bundle: env.bundle, owner: .cli)
        #expect(try MacDiskConversion.isASIF(env.bundle.diskURL))
        let state = env.images.state.withLock { $0 }
        #expect(state.attached.isEmpty)
        #expect(state.created.values.first == UInt64(env.original.count))
        let copied = try #require(state.contents.values.first)
        // The copy may stop at the last data: what is past it reads as zeros in a new image.
        #expect(copied == env.original.prefix(copied.count))
        #expect(env.original.dropFirst(copied.count).allSatisfy { $0 == 0 })
        #expect(copied.prefix(8) == Data("EFI PART".utf8))
        #expect(!FileManager.default.fileExists(atPath: env.converting.path))
        #expect(!FileManager.default.fileExists(atPath: env.raw.path))
        let mode = try FileManager.default.attributesOfItem(atPath: env.bundle.diskURL.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }

    @Test func refusesLinuxASIFRunningAndSuspended() async throws {
        let linux = try Env(guest: .linux)
        defer { linux.cleanup() }
        await #expect(throws: NidoError.convertDiskNeedsMac("mac")) {
            try await linux.conversion().convert(bundle: linux.bundle, owner: .cli)
        }

        let asif = try Env(diskData: Data("shdw".utf8) + Data(count: 4092))
        defer { asif.cleanup() }
        await #expect(throws: NidoError.diskAlreadyASIF("mac")) {
            try await asif.conversion().convert(bundle: asif.bundle, owner: .cli)
        }

        let running = try Env()
        defer { running.cleanup() }
        let lock = try BundleLock.acquire(running.bundle, owner: .app)
        await #expect(throws: NidoError.vmMustBeStopped("mac")) {
            try await running.conversion().convert(bundle: running.bundle, owner: .cli)
        }
        lock.release()

        let suspended = try Env()
        defer { suspended.cleanup() }
        try Data("saved".utf8).write(to: suspended.bundle.stateURL)
        _ = try suspended.bundle.updateConfig { $0.suspendedConfigHash = $0.stateHash() }
        await #expect(throws: NidoError.convertDiskSuspended("mac")) {
            try await suspended.conversion().convert(bundle: suspended.bundle, owner: .cli)
        }
        #expect(try Data(contentsOf: suspended.bundle.diskURL) == suspended.original)
    }

    /// A failed attach leaves the raw disk as it was and nothing beside it.
    @Test func failureKeepsTheOldDisk() async throws {
        let env = try Env()
        defer { env.cleanup() }
        env.images.state.withLock { $0.attachFails = true }
        await #expect(throws: NidoError.self) {
            try await env.conversion().convert(bundle: env.bundle, owner: .cli)
        }
        #expect(try Data(contentsOf: env.bundle.diskURL) == env.original)
        #expect(!FileManager.default.fileExists(atPath: env.converting.path))
        #expect(!FileManager.default.fileExists(atPath: env.raw.path))
    }

    /// A crash at any step, then the recovery: before the new image is in place the old disk is
    /// back untouched; once it is, the conversion is finished.
    @Test(arguments: [MacDiskConversion.Step.imageFilled, .rawMoved, .asifInPlace])
    func crashThenRecovery(step: MacDiskConversion.Step) async throws {
        let env = try Env()
        defer { env.cleanup() }
        var conversion = env.conversion()
        conversion.fault = { if $0 == step { throw DiskConversion.SimulatedCrash() } }
        await #expect(throws: DiskConversion.SimulatedCrash.self) {
            try await conversion.convert(bundle: env.bundle, owner: .cli)
        }
        MacDiskConversion.recoverInterrupted(bundle: env.bundle)
        if step == .asifInPlace {
            #expect(try MacDiskConversion.isASIF(env.bundle.diskURL))
        } else {
            #expect(try Data(contentsOf: env.bundle.diskURL) == env.original)
        }
        #expect(!FileManager.default.fileExists(atPath: env.converting.path))
        #expect(!FileManager.default.fileExists(atPath: env.raw.path))
    }

    /// The recovery runs before any use of the bundle (start, clone, snapshot).
    @Test func recoveryRunsBeforeUse() async throws {
        let env = try Env()
        defer { env.cleanup() }
        var conversion = env.conversion()
        conversion.fault = { if $0 == .rawMoved { throw DiskConversion.SimulatedCrash() } }
        await #expect(throws: DiskConversion.SimulatedCrash.self) {
            try await conversion.convert(bundle: env.bundle, owner: .cli)
        }
        #expect(!FileManager.default.fileExists(atPath: env.bundle.diskURL.path))
        _ = SnapshotStore(bundle: env.bundle).recoverInterruptedOperations()
        #expect(try Data(contentsOf: env.bundle.diskURL) == env.original)
    }
}
