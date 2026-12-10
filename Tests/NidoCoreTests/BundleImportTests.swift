// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCore

private let mib: UInt64 = 1 << 20
private let validKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOO97YvP4YWGQwUFq+UeOnyDKkD29RZ8VdmeuGgPzeS6"

/// Importing a `.nidovm` made elsewhere (#28): nothing of its config is trusted.
@Suite struct BundleImportTests {
    private struct Env {
        let tmp: URL
        let paths: NidoPaths
        /// The bundle received from someone else: a VM of another Nido root.
        let foreign: VMBundle

        init() throws {
            tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nido-import-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            paths = NidoPaths(root: tmp.appendingPathComponent("VMs"))
            try paths.ensureRoot()
            let elsewhere = NidoPaths(root: tmp.appendingPathComponent("Elsewhere"))
            let image = tmp.appendingPathComponent("base.img")
            try Data(repeating: 0xAB, count: Int(mib)).write(to: image)
            foreign = try VMFactory(paths: elsewhere, runner: SystemProcessRunner()).createLinux(
                LinuxVMRequest(
                    name: try VMName("dono"), baseImage: image, cpuCount: 2, memoryBytes: 2048 * mib,
                    diskBytes: 4 * mib, publicKey: validKey, profile: .empty))
        }

        func importer() -> VMCloner { VMCloner(paths: paths, runner: SystemProcessRunner(), passwords: MemoryGuestPasswordStore()) }
        func cleanup() { try? FileManager.default.removeItem(at: tmp) }
        func rootEntries() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: paths.root.path).sorted()
        }
    }

    /// The import gets a new identity and none of the grants the sender's config asked for; the
    /// sender's logs, host keys, saved state and snapshots stay behind; the received bundle is
    /// untouched.
    @Test func importsWithANewIdentityAndNoGrants() async throws {
        let env = try Env()
        defer { env.cleanup() }
        let sent = try env.foreign.updateConfig {
            $0.sharedFolders = [SharedFolder(name: "home", hostPath: "/Users", readOnly: false)]
            $0.rosetta = true
            $0.installerISOPath = "/Volumes/x/evil.iso"
            $0.sshPublicKeyPath = "/Users/someone/.ssh/id.pub"
            $0.agentAccess = true
            $0.isTemplate = true
            $0.audio = .outputAndMicrophone
            $0.controlledNetwork = false
        }
        let leftBehind = [
            "console.log", "known_hosts", "egress.json", "state.vzvmsave", ".DS_Store", "gvproxy.log",
            "ssh-forward.json", "fresh-start.log",
        ]
        for name in leftBehind {
            try Data("x".utf8).write(to: env.foreign.url.appendingPathComponent(name))
        }
        try FileManager.default.createDirectory(
            at: env.foreign.url.appendingPathComponent("snapshots/abc"), withIntermediateDirectories: true)
        let before = try FileManager.default.contentsOfDirectory(atPath: env.foreign.url.path).sorted()

        let imported = try await env.importer().importBundle(at: env.foreign.url, as: try VMName("ospite"))
        let config = try imported.readConfig()
        #expect(config.name.rawValue == "ospite")
        #expect(config.id != sent.id && config.macAddress != sent.macAddress)
        #expect(config.sharedFolders.isEmpty && !config.rosetta)
        #expect(config.installerISOPath == nil && config.sshPublicKeyPath == nil)
        #expect(config.agentAccess == nil && !config.isTemplate)
        #expect(config.audio == nil)
        #expect(config.controlledNetwork == true)
        #expect(config.suspendedConfigHash == nil)
        #expect(try Data(contentsOf: imported.machineIdentifierURL)
            != (try Data(contentsOf: env.foreign.machineIdentifierURL)))
        for name in leftBehind + ["snapshots"] {
            #expect(!FileManager.default.fileExists(atPath: imported.url.appendingPathComponent(name).path))
        }
        #expect(try Data(contentsOf: imported.diskURL) == (try Data(contentsOf: env.foreign.diskURL)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: env.foreign.url.path).sorted() == before)
        #expect(try env.rootEntries() == ["ospite.nidovm"])
    }

    /// A symbolic link anywhere at the bundle's top level is refused, and nothing is left behind.
    @Test func refusesASymlink() async throws {
        let env = try Env()
        defer { env.cleanup() }
        try FileManager.default.createSymbolicLink(
            at: env.foreign.url.appendingPathComponent("console.log"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        await #expect(throws: NidoError.importRefused(L10n.string("symbolic link: \("console.log")"))) {
            try await env.importer().importBundle(at: env.foreign.url, as: try VMName("ospite"))
        }
        #expect(try env.rootEntries().isEmpty)
    }

    /// A machine file replaced by a link is refused too (it would make the VM read a Mac file).
    @Test func refusesALinkedDisk() async throws {
        let env = try Env()
        defer { env.cleanup() }
        try FileManager.default.removeItem(at: env.foreign.diskURL)
        try FileManager.default.createSymbolicLink(at: env.foreign.diskURL, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        await #expect(throws: NidoError.importRefused(L10n.string("symbolic link: \("disk.img")"))) {
            try await env.importer().importBundle(at: env.foreign.url, as: try VMName("ospite"))
        }
        #expect(try env.rootEntries().isEmpty)
    }

    /// A file Nido doesn't know is refused rather than copied or ignored.
    @Test func refusesAnUnexpectedFile() async throws {
        let env = try Env()
        defer { env.cleanup() }
        try Data("#!/bin/sh".utf8).write(to: env.foreign.url.appendingPathComponent("run-me.sh"))
        await #expect(throws: NidoError.importRefused(L10n.string("unexpected file: \("run-me.sh")"))) {
            try await env.importer().importBundle(at: env.foreign.url, as: try VMName("ospite"))
        }
        #expect(try env.rootEntries().isEmpty)
    }

    /// A folder that isn't a bundle, or a bundle of this root (use clone), is refused.
    @Test func refusesNonBundlesAndOwnVMs() async throws {
        let env = try Env()
        defer { env.cleanup() }
        let empty = env.tmp.appendingPathComponent("vuoto.nidovm")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        await #expect(throws: NidoError.importRefused(L10n.string("not a Nido VM: config.json is missing"))) {
            try await env.importer().importBundle(at: empty, as: try VMName("ospite"))
        }
        let own = try await env.importer().importBundle(at: env.foreign.url, as: try VMName("ospite"))
        await #expect(throws: NidoError.importRefused(L10n.string("this VM is already in Nido: clone it instead"))) {
            try await env.importer().importBundle(at: own.url, as: try VMName("altro"))
        }
    }
}
