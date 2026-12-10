// SPDX-License-Identifier: Apache-2.0
import Foundation
import NidoCore

/// `nido clone`: the logic, testable without ArgumentParser.
extension CLISupport {
    /// Clones the stopped VM `source` as `target` (bundle lock with owner `.cli`). Returns the
    /// stdout text: what was copied and what was not (suspended state, snapshots); for macOS also
    /// the steps to run once in the clone (`VMCloner.cloneNotes`).
    public static func cloneVM(
        source: String, target: String, paths: NidoPaths, runner: ProcessRunner = SystemProcessRunner(),
        diskKey: DiskKeyChoice = .shared, diskKeys: any DiskKeyStore = KeychainDiskKeyStore()
    ) async throws -> String {
        let sourceName = try VMName(source)
        let targetName = try VMName(target)
        // Read only, before the clone: what the copy leaves behind (the source keeps it all).
        let bundle = try VMBundle.open(sourceName, paths: paths)
        let config = try? bundle.readConfig()
        let suspended = config.map(bundle.hasSuspendedState) ?? false
        let snapshots = (try? SnapshotStore(bundle: bundle).list().count) ?? 0

        let result = try await VMCloner(
            paths: paths, runner: runner, passwords: KeychainGuestPasswordStore(), diskKeys: diskKeys
        ).cloneReportingNotes(sourceName, as: targetName, owner: .cliOperation, diskKey: diskKey)
        let clone = result.bundle
        var lines: [String]
        let (copy, source) = (clone.displayName, bundle.displayName)
        if result.guest == .macos {
            lines = [L10n.string("VM \(copy) created as a copy of \(source): new network address and new machine identifier.")]
        } else {
            lines = [L10n.string("VM \(copy) created as a copy of \(source): new network address and new identity; at first boot its host name becomes \(copy).")]
        }
        if suspended {
            lines.append(L10n.string("The suspended state of \(source) wasn’t copied: the copy will cold-boot."))
        }
        if snapshots > 0 {
            lines.append(L10n.string("\(source)’s \(snapshots) snapshots weren’t copied."))
        }
        if config?.hasEncryptedDisk == true {
            lines.append(Self.diskKeyLine(diskKey, copy: copy, source: source))
        }
        if !result.cloneNotes.isEmpty {
            lines.append(L10n.string("Run these once in the copy, in the guest’s Terminal:"))
            lines += result.cloneNotes.map { "  " + $0 }
        }
        return lines.joined(separator: "\n")
    }

    /// What a copy of an encrypted disk got as its key (#20).
    static func diskKeyLine(_ choice: DiskKeyChoice, copy: String, source: String) -> String {
        switch choice {
        case .shared:
            L10n.string("\(copy)’s encrypted disk has the same passphrase as \(source)’s, in its own Keychain item: whoever has one can open both disks.")
        case .new:
            L10n.string("\(copy)’s encrypted disk is a full copy with its own passphrase.")
        }
    }
}

extension CLISupport {
    /// `nido import <path> [--name <name>]` (#28): the bundle at `path`, made elsewhere, becomes
    /// the new VM `name` (default: the folder's name without `.nidovm`). Returns what to tell the
    /// user: what the VM didn't keep, and what is left to do.
    public static func importVM(
        path: String, name: String?, paths: NidoPaths, runner: ProcessRunner = SystemProcessRunner()
    ) async throws -> String {
        let source = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        let target = try VMName(name ?? source.deletingPathExtension().lastPathComponent)
        let bundle = try await VMCloner(paths: paths, runner: runner, passwords: KeychainGuestPasswordStore())
            .importBundle(at: source, as: target)
        let config = try bundle.readConfig()
        let vm = bundle.displayName
        var lines = [
            L10n.string("VM \(vm) imported, with a new identity. Nothing the sender’s settings asked for was kept: no shared folders, Rosetta, clipboard, sound, USB, port forwards or other networks."),
            L10n.string("Its network is the controlled one with no domain allowed: allow what it needs with nido net allow \(vm) <domain>."),
        ]
        if config.hasEncryptedDisk {
            lines.append(L10n.string("Its disk is encrypted: enter its passphrase with nido disk-key import \(vm) before starting it."))
        }
        if config.guest == .macos {
            lines.append(L10n.string("Run these once in the copy, in the guest’s Terminal:"))
            lines += VMCloner.cloneNotes(guest: .macos, name: target).map { "  " + $0 }
        }
        return lines.joined(separator: "\n")
    }
}
