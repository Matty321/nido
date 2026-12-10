// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCLI
@testable import NidoCore

/// `nido iso detach` (#10): the installer ISO of a stopped VM made with `nido create --iso`.
@Suite(.italian) struct ISODetachTests {
    private struct Env {
        let tmp: URL
        let paths: NidoPaths
        let bundle: VMBundle

        init(iso: String? = "/Users/Shared/alpine.iso") throws {
            tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nido-tests-iso-\(UUID().uuidString)")
            paths = NidoPaths(root: tmp.appendingPathComponent("VMs", isDirectory: true))
            try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
            var config = VMConfig(
                id: UUID(), name: try VMName("inst"), guest: .linux, cpuCount: 2,
                memoryBytes: 4 << 30, diskBytes: 20 << 30, macAddress: "02:00:00:00:00:01")
            config.installerISOPath = iso
            bundle = try VMBundle.create(config: config, paths: paths)
        }

        func detach() throws -> String { try CLISupport.isoDetach(vm: "inst", paths: paths) }
        var config: VMConfig? { try? bundle.readConfig() }
        func cleanup() { try? FileManager.default.removeItem(at: tmp) }
    }

    @Test func detachRemovesTheISOOfAStoppedVM() throws {
        let env = try Env()
        defer { env.cleanup() }
        let message = try env.detach()
        #expect(env.config?.installerISOPath == nil && env.config?.madeFromISO == true)
        #expect(message.contains("/Users/Shared/alpine.iso"))
        #expect(message.contains("prossimo avvio di inst"))
        #expect(BundleLock.holder(env.bundle) == nil)
        // Nothing left to detach.
        #expect(throws: NidoError.noInstallerISO("inst")) { _ = try env.detach() }
    }

    /// Running (in the app or in `nido start`), suspended or without an ISO: refused, nothing written.
    @Test func refusedUnlessStoppedWithAnISO() throws {
        let env = try Env()
        defer { env.cleanup() }
        let before = try Data(contentsOf: env.bundle.configURL)

        let app = try BundleLock.acquire(env.bundle, owner: .app)
        #expect(throws: NidoError.vmRunningInApp("inst")) { _ = try env.detach() }
        app.release()
        let cli = try BundleLock.acquire(env.bundle, owner: .cli)
        #expect(throws: NidoError.vmMustBeStopped("inst")) { _ = try env.detach() }
        cli.release()

        try Data(repeating: 1, count: 64).write(to: env.bundle.stateURL)
        try env.bundle.updateConfig { $0.suspendedConfigHash = "abc" }
        let suspended = try Data(contentsOf: env.bundle.configURL)
        #expect(throws: NidoError.installerISOSuspended("inst")) { _ = try env.detach() }
        #expect(try Data(contentsOf: env.bundle.configURL) == suspended)
        #expect(before != suspended)

        let plain = try Env(iso: nil)
        defer { plain.cleanup() }
        #expect(throws: NidoError.noInstallerISO("inst")) { _ = try plain.detach() }
    }
}
