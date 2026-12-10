// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCore

/// Sound for Linux VMs (#25): the `audio` key of `config.json`.
@Suite struct GuestAudioTests {
    private static func config() throws -> VMConfig {
        VMConfig(
            id: UUID(), name: try VMName("suono"), guest: .linux, cpuCount: 2, memoryBytes: 2 << 30,
            diskBytes: 8 << 30, macAddress: "02:00:00:00:00:01")
    }

    /// Off by default and not written; each setting round-trips under its own value; an unknown
    /// value reads as off (never as the microphone).
    @Test func keyIsWrittenOnlyWhenOn() throws {
        var config = try Self.config()
        #expect(config.audio == nil)
        #expect(!String(decoding: try config.encoded(), as: UTF8.self).contains("\"audio\""))
        for setting in [GuestAudio.output, .outputAndMicrophone] {
            config.audio = setting
            let text = String(decoding: try config.encoded(), as: UTF8.self)
            #expect(text.contains("\"audio\":\"\(setting.rawValue)\"") || text.contains("\"audio\" : \"\(setting.rawValue)\""))
            #expect(try JSONDecoder().decode(VMConfig.self, from: try config.encoded()).audio == setting)
        }
        #expect(GuestAudio.output.rawValue == "output")
        #expect(GuestAudio.outputAndMicrophone.rawValue == "output-microphone")

        var json = try JSONSerialization.jsonObject(with: try config.encoded()) as! [String: Any]
        json["audio"] = "microphone-only"
        let unknown = try JSONDecoder().decode(VMConfig.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(unknown.audio == nil)
    }

    /// The sound device changes the machine: a state saved without it doesn't resume with it.
    @Test func eachSettingIsItsOwnMachine() throws {
        var config = try Self.config()
        let off = config.stateHash()
        config.audio = .output
        let output = config.stateHash()
        config.audio = .outputAndMicrophone
        let both = config.stateHash()
        #expect(Set([off, output, both]).count == 3)
    }

    /// #26 (same kind of key): `spiceClipboard` is written only when true and changes the machine
    /// only for a VM with a screen.
    @Test func spiceClipboardKey() throws {
        var config = try Self.config()
        #expect(!config.spiceClipboard)
        #expect(!String(decoding: try config.encoded(), as: UTF8.self).contains("spiceClipboard"))
        let cloud = config.stateHash()
        config.spiceClipboard = true
        #expect(try JSONDecoder().decode(VMConfig.self, from: try config.encoded()).spiceClipboard)
        #expect(config.stateHash() == cloud)
        config.madeFromISO = true
        let with = config.stateHash()
        config.spiceClipboard = false
        #expect(config.stateHash() != with)
    }

    @Test func macAndSuspendedVMsAreRefused() throws {
        let paths = NidoPaths(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("nido-audio-\(UUID().uuidString)", isDirectory: true))
        try paths.ensureRoot()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        var mac = VMConfig(
            id: UUID(), name: try VMName("mac"), guest: .macos, cpuCount: 4, memoryBytes: 8 << 30,
            diskBytes: 64 << 30, macAddress: "02:00:00:00:00:02")
        let macBundle = try VMBundle.create(config: mac, paths: paths)
        #expect(throws: NidoError.audioNotForMac("mac")) {
            try GuestAudio.set(.output, on: &mac, bundle: macBundle)
        }
        let linux = try VMBundle.create(config: try Self.config(), paths: paths)
        try Data("saved".utf8).write(to: linux.stateURL)
        var config = try linux.updateConfig { $0.suspendedConfigHash = $0.stateHash() }
        #expect(throws: NidoError.audioSuspended("suono")) {
            try GuestAudio.set(.output, on: &config, bundle: linux)
        }
        try GuestAudio.set(nil, on: &config, bundle: linux)
        #expect(config.audio == nil)
    }
}
