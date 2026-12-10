// SPDX-License-Identifier: Apache-2.0
import Foundation
import Synchronization
import Testing
@testable import NidoCLI
@testable import NidoCore

/// An image that opens only with `passphrase`.
private struct OpensWith: DiskImageTool {
    let passphrase: String
    func createEncrypted(at url: URL, bytes: UInt64, passphrase: DiskPassphrase) throws {}
    func attach(_ url: URL, passphrase: DiskPassphrase) throws -> String {
        guard passphrase.value == self.passphrase else { throw NidoError.diskImageFailed("wrong passphrase") }
        return "/dev/disk7"
    }
    func attachedDevice(of url: URL) throws -> String? { nil }
    func detach(_ device: String) throws {}
}

@Suite(.italian) struct DiskKeyCommandTests {
    private struct Env {
        let tmp: URL
        let paths: NidoPaths
        let id = UUID()
        let keys = MemoryDiskKeyStore()

        init() throws {
            tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nido-test-diskkey-\(UUID().uuidString)")
            paths = NidoPaths(root: tmp.appendingPathComponent("VMs", isDirectory: true))
            var config = VMConfig(
                id: id, name: try VMName("enc"), guest: .linux, cpuCount: 2, memoryBytes: 1 << 30,
                diskBytes: 1 << 20, macAddress: "02:00:00:00:00:01")
            config.diskFormat = .encryptedASIF
            _ = try VMBundle.create(config: config, paths: paths)
        }

        var transfer: DiskKeyTransfer { DiskKeyTransfer(keys: keys, images: OpensWith(passphrase: "right-one")) }
        func cleanup() { try? FileManager.default.removeItem(at: tmp) }
    }

    /// Without a terminal one line of stdin is read; only a passphrase that opens the disk is kept.
    @Test func importKeepsAPassphraseFromStdinThatOpensTheDisk() throws {
        let env = try Env()
        defer { env.cleanup() }
        #expect(throws: NidoError.diskPassphraseRejected("enc")) {
            try CLISupport.importDiskPassphrase(
                vm: "enc", paths: env.paths, transfer: env.transfer, stdinIsTerminal: false,
                readStdinLine: { "wrong" }, askPassphrase: { _ in nil })
        }
        #expect(try env.keys.read(vm: env.id) == nil)
        let line = try CLISupport.importDiskPassphrase(
            vm: "enc", paths: env.paths, transfer: env.transfer, stdinIsTerminal: false,
            readStdinLine: { "right-one" }, askPassphrase: { _ in nil })
        #expect(line.contains("enc") && line.contains("Portachiavi"))
        #expect(try env.keys.read(vm: env.id)?.value == "right-one")
    }

    /// At a terminal the passphrase is asked without echo, never read from a line it would show.
    @Test func aTerminalIsAskedWithoutEcho() throws {
        let env = try Env()
        defer { env.cleanup() }
        let prompts = Mutex<[String]>([])
        #expect(throws: CLIError.noTerminalForPassword) {
            try CLISupport.importDiskPassphrase(
                vm: "enc", paths: env.paths, transfer: env.transfer, stdinIsTerminal: true,
                readStdinLine: { Issue.record("stdin read at a terminal"); return "right-one" },
                askPassphrase: { prompt in prompts.withLock { $0.append(prompt) }; return nil })
        }
        #expect(prompts.withLock { $0.count == 1 && $0[0].contains("enc") })
        let line = try CLISupport.importDiskPassphrase(
            vm: "enc", paths: env.paths, transfer: env.transfer, stdinIsTerminal: true,
            readStdinLine: { nil }, askPassphrase: { _ in "right-one" })
        #expect(line.contains("enc"))
    }
}
