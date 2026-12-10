// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCLI
@testable import NidoCore

/// `nido audio on|off <vm> [--microphone]` (#25).
@Suite(.italian) struct AudioCommandTests {
    private struct Env {
        let paths: NidoPaths
        init() throws {
            paths = NidoPaths(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("nido-tests-audio-\(UUID().uuidString)", isDirectory: true))
            try paths.ensureRoot()
        }
        func cleanup() { try? FileManager.default.removeItem(at: paths.root) }

        @discardableResult
        func makeVM(_ name: String, guest: GuestOS = .linux) throws -> VMBundle {
            try VMBundle.create(config: VMConfig(
                id: UUID(), name: try VMName(name), guest: guest, cpuCount: 2, memoryBytes: 2 << 30,
                diskBytes: 8 << 30, macAddress: "02:00:00:00:00:01"), paths: paths)
        }
    }

    @Test func onOffAndTheMicrophone() throws {
        let env = try Env()
        defer { env.cleanup() }
        let vm = "web"
        let bundle = try env.makeVM(vm)
        let kernel = L10n.string("The VM’s kernel needs sound support: Debian’s cloud kernel has none. In a Debian VM, run this once, restart it, then add your user to the audio group (sudo usermod -aG audio $USER):")
            + "\n  " + LinuxDistribution.debianGenericKernelCommand

        #expect(try CLISupport.audioSet(vm: vm, setting: .output, paths: env.paths)
            == L10n.string("\(vm) plays sound on the Mac from its next start.") + "\n" + kernel)
        #expect(try bundle.readConfig().audio == .output)
        #expect(try CLISupport.audioSet(vm: vm, setting: .output, paths: env.paths)
            == L10n.string("\(vm) already has this sound setting."))

        #expect(try CLISupport.audioSet(vm: vm, setting: .outputAndMicrophone, paths: env.paths)
            == L10n.string("\(vm) plays sound on the Mac and hears its microphone from its next start. macOS asks once whether Nido may use the microphone.") + "\n" + kernel)
        #expect(try bundle.readConfig().audio == .outputAndMicrophone)

        #expect(try CLISupport.audioSet(vm: vm, setting: nil, paths: env.paths)
            == L10n.string("\(vm) starts without sound from now on."))
        #expect(try bundle.readConfig().audio == nil)
        #expect(try CLISupport.audioSet(vm: vm, setting: nil, paths: env.paths)
            == L10n.string("\(vm) has no sound."))
    }

    @Test func macVMsAreRefused() throws {
        let env = try Env()
        defer { env.cleanup() }
        try env.makeVM("mac", guest: .macos)
        #expect(throws: NidoError.audioNotForMac("mac")) {
            try CLISupport.audioSet(vm: "mac", setting: .output, paths: env.paths)
        }
    }
}
