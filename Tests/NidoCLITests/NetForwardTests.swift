// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCLI
@testable import NidoCore

@Suite(.italian) struct NetForwardTests {
    private struct Env {
        let tmp: URL
        let paths: NidoPaths
        let bundle: VMBundle

        init(controlled: Bool = true) throws {
            tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nido-tests-fwd-\(UUID().uuidString)")
            paths = NidoPaths(root: tmp.appendingPathComponent("VMs", isDirectory: true))
            try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
            var config = VMConfig(
                id: UUID(), name: try VMName("vm"), guest: .linux, cpuCount: 2,
                memoryBytes: 4 << 30, diskBytes: 20 << 30, macAddress: "02:00:00:00:00:01")
            config.controlledNetwork = controlled
            bundle = try VMBundle.create(config: config, paths: paths)
        }

        func add(_ spec: String) throws -> String { try CLISupport.netForwardAdd(vm: "vm", spec: spec, paths: paths) }
        func remove(_ port: String) throws -> String { try CLISupport.netForwardRemove(vm: "vm", macPort: port, paths: paths) }
        func list() throws -> String { try CLISupport.netForwardList(vm: "vm", paths: paths) }
        var forwards: [PortForward] { (try? bundle.readConfig().portForwards) ?? [] }

        func cleanup() { try? FileManager.default.removeItem(at: tmp) }
    }

    @Test func addWritesTheForwardOfAStoppedVM() throws {
        let env = try Env()
        defer { env.cleanup() }
        let message = try env.add("8080:80")
        #expect(env.forwards == [PortForward(hostPort: 8080, guestPort: 80)])
        #expect(message.contains("127.0.0.1:8080 → porta 80 di vm"))
        #expect(message.contains("prossimo avvio di vm"))
        // Says who else can reach it: any program of the Mac.
        #expect(message.contains("Qualsiasi programma di questo Mac"))
        #expect(BundleLock.holder(env.bundle) == nil)
    }

    @Test func listShowsTheForwardsAndRemoveTakesOneAway() throws {
        let env = try Env()
        defer { env.cleanup() }
        #expect(try env.list() == "Nessun inoltro di porta per vm.")
        _ = try env.add("8080:80")
        _ = try env.add("8443:443")
        let list = try env.list()
        #expect(list.contains("Inoltri di porta di vm:"))
        #expect(list.contains("127.0.0.1:8080 → 80"))
        #expect(list.contains("127.0.0.1:8443 → 443"))
        let removed = try env.remove("8080")
        #expect(removed.contains("127.0.0.1:8080"))
        #expect(env.forwards == [PortForward(hostPort: 8443, guestPort: 443)])
        #expect(throws: NidoError.invalidPortForward("nessun inoltro usa la porta 8080 del Mac")) {
            _ = try env.remove("8080")
        }
    }

    @Test func malformedSpecsAreRefused() throws {
        let env = try Env()
        defer { env.cleanup() }
        let usage = NidoError.invalidPortForward("scrivilo come portaMac:portaGuest, per esempio 8080:80")
        for spec in ["8080", "abc:80", "8080:", ":80", "8080:80:1", " 8080:80", "+8080:80", "8080:-1", "70000:80", "8080:99999", "１２３４:80"] {
            #expect(throws: usage, "\(spec)") { _ = try env.add(spec) }
        }
        #expect(throws: NidoError.invalidPortForward("la porta del guest deve essere tra 1 e 65535")) {
            _ = try env.add("8080:0")
        }
        #expect(throws: NidoError.invalidPortForward("la porta 80 del Mac è sotto 1024")) { _ = try env.add("80:80") }
        #expect(throws: usage) { _ = try env.remove("abc") }
        #expect(env.forwards.isEmpty)
    }

    @Test func theSameMacPortTwiceIsRefused() throws {
        let env = try Env()
        defer { env.cleanup() }
        _ = try env.add("8080:80")
        #expect(throws: NidoError.invalidPortForward("la porta 8080 del Mac è inoltrata due volte")) {
            _ = try env.add("8080:443")
        }
        #expect(env.forwards == [PortForward(hostPort: 8080, guestPort: 80)])
    }

    @Test func aRunningVMIsRefusedAndUnchanged() throws {
        let env = try Env()
        defer { env.cleanup() }
        _ = try env.add("8080:80")
        let cli = try BundleLock.acquire(env.bundle, owner: .cli)
        #expect(throws: NidoError.vmMustBeStopped("vm")) { _ = try env.add("8443:443") }
        #expect(throws: NidoError.vmMustBeStopped("vm")) { _ = try env.remove("8080") }
        cli.release()
        let app = try BundleLock.acquire(env.bundle, owner: .app)
        #expect(throws: NidoError.vmRunningInApp("vm")) { _ = try env.add("8443:443") }
        app.release()
        #expect(env.forwards == [PortForward(hostPort: 8080, guestPort: 80)])
    }

    /// Without the controlled network gvproxy doesn't run: a forward would do nothing.
    @Test func aVMOnApplesNATIsRefused() throws {
        let env = try Env(controlled: false)
        defer { env.cleanup() }
        #expect(throws: NidoError.invalidPortForward("vm non usa la rete controllata")) { _ = try env.add("8080:80") }
        #expect(env.forwards.isEmpty)
    }

    @Test func aTemplateIsRefused() throws {
        let env = try Env()
        defer { env.cleanup() }
        try env.bundle.updateConfig { $0.isTemplate = true }
        #expect(throws: NidoError.isTemplate("vm")) { _ = try env.add("8080:80") }
        #expect(env.forwards.isEmpty)
    }
}
