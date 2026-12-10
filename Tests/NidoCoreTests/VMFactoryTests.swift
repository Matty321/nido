// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCore

private let validKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOO97YvP4YWGQwUFq+UeOnyDKkD29RZ8VdmeuGgPzeS6"
private let mib: UInt64 = 1024 * 1024

private struct SeedRunner: ProcessRunner {
    let status: Int32
    func run(executable: URL, arguments: [String]) throws -> ProcessResult {
        if status == 0, arguments.count > 6 {
            FileManager.default.createFile(
                atPath: arguments[6], contents: Data("iso".utf8), attributes: [.posixPermissions: 0o644])
        }
        return ProcessResult(status: status, stdout: Data(), stderr: Data())
    }
}

private func mode(_ url: URL) throws -> Int {
    (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue
}

private struct Env {
    let tmp: URL
    let paths: NidoPaths
    let image: URL
    init() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nido-factory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        paths = NidoPaths(root: tmp.appendingPathComponent("VMs"))
        image = tmp.appendingPathComponent("base.img")
        try Data(count: Int(mib)).write(to: image)
    }
    func request(name: String = "vm1", disk: UInt64, image: URL? = nil, key: String = validKey) throws -> LinuxVMRequest {
        LinuxVMRequest(
            name: try VMName(name), baseImage: image ?? self.image, cpuCount: 2,
            memoryBytes: 2048 * mib, diskBytes: disk, publicKey: key)
    }
    func cleanup() { try? FileManager.default.removeItem(at: tmp) }
}

/// Records the staged `network-config` before writing a fake ISO.
private final class NetworkConfigRecorder: ProcessRunner, @unchecked Sendable {
    nonisolated(unsafe) var networkConfig: String?
    nonisolated(unsafe) var userData: String?
    func run(executable: URL, arguments: [String]) throws -> ProcessResult {
        networkConfig = try? String(contentsOfFile: arguments[7] + "/network-config", encoding: .utf8)
        userData = try? String(contentsOfFile: arguments[7] + "/user-data", encoding: .utf8)
        FileManager.default.createFile(
            atPath: arguments[6], contents: Data("iso".utf8), attributes: [.posixPermissions: 0o644])
        return ProcessResult(status: 0, stdout: Data(), stderr: Data())
    }
}

@Suite(.italian) struct VMFactoryTests {
    @Test func seedPinsDHCPIdentifierToTheVMMAC() throws {
        let env = try Env()
        defer { env.cleanup() }
        let recorder = NetworkConfigRecorder()
        let bundle = try VMFactory(paths: env.paths, runner: recorder, host: .appleSilicon).createLinux(try env.request(disk: 4 * mib))
        let config = try bundle.readConfig()
        #expect(recorder.networkConfig == (try CloudInitSeed.networkConfig(macAddress: config.macAddress)))
    }

    /// #12: a VM made on the private network gets the lowest free address, and cloud-init gives it
    /// to its second card from the first boot.
    @Test func newVMOnThePrivateNetwork() throws {
        let env = try Env()
        defer { env.cleanup() }
        let recorder = NetworkConfigRecorder()
        let factory = VMFactory(paths: env.paths, runner: recorder, host: .appleSilicon)
        let first = try factory.createLinux(try env.request(disk: 4 * mib))
        #expect(try first.readConfig().privateNetwork == nil)
        var request = try env.request(name: "vm2", disk: 4 * mib)
        request.privateNetwork = true
        let bundle = try factory.createLinux(request)
        let config = try bundle.readConfig()
        let member = try #require(config.privateNetwork)
        #expect(member.address == "10.97.0.1")
        #expect(recorder.networkConfig
            == (try CloudInitSeed.networkConfig(macAddress: config.macAddress, privateNetwork: member)))
    }

    @Test func createsCompleteBundle() throws {
        let env = try Env()
        defer { env.cleanup() }
        let factory = VMFactory(paths: env.paths, runner: SeedRunner(status: 0), host: .appleSilicon)
        let bundle = try factory.createLinux(try env.request(disk: 4 * mib))

        let size = (try FileManager.default.attributesOfItem(atPath: bundle.diskURL.path)[.size] as! NSNumber).uint64Value
        #expect(size == 4 * mib)
        for url in [bundle.diskURL, bundle.nvramURL, bundle.machineIdentifierURL, bundle.seedURL, bundle.configURL] {
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(try mode(url) == 0o600)
        }
        let config = try bundle.readConfig()
        #expect(!config.macAddress.isEmpty)
        #expect(config.guest == .linux)
        #expect(config.diskBytes == 4 * mib)
        #expect(config.clipboardSharing == false)
        // Schema 2, no shares, and the guest mounts /mnt/nido by itself (cloud-init `mounts`).
        #expect(config.schemaVersion == VMConfig.currentSchemaVersion)
        #expect(config.sharedFolders.isEmpty)
        #expect(config.guestMountsSharedFolders)
        #expect(try Data(contentsOf: bundle.machineIdentifierURL).count > 0)
    }

    /// The phase-2 choice of the wizard is recorded in the new VM's config, never in its seed.
    @Test func pendingProvisioningIsRecorded() throws {
        let env = try Env()
        defer { env.cleanup() }
        var request = try env.request(disk: 4 * mib)
        request.pendingProvisioning = PendingProvisioning(ollama: true, model: "qwen3:0.6b")
        let bundle = try VMFactory(paths: env.paths, runner: SeedRunner(status: 0), host: .appleSilicon).createLinux(request)
        #expect(try bundle.readConfig().pendingProvisioning == PendingProvisioning(ollama: true, model: "qwen3:0.6b"))
    }

    /// A new VM is on the controlled network from its first boot (gvproxy needs no IP forwarding
    /// on the Mac), with its distribution's base list: Debian and Ubuntu.
    @Test func newVMIsControlledWithTheBaseList() throws {
        let env = try Env()
        defer { env.cleanup() }
        for (name, distribution) in [("deb", LinuxDistribution.debian13), ("ubu", .ubuntu2604)] {
            var request = try env.request(name: name, disk: 4 * mib)
            request.distribution = distribution
            let bundle = try VMFactory(paths: env.paths, runner: SeedRunner(status: 0), host: .appleSilicon).createLinux(request)
            #expect(try bundle.readConfig().controlledNetwork == true)
            // Its seed turns the background requests off: no "Spegni" suggestion.
            #expect(try bundle.readConfig().backgroundRequestsOff == true)
            #expect(!GuestBackgroundRequests.mayNeedQuieting(bundle: bundle))
            #expect(!EgressPolicy.base(for: distribution).allow.isEmpty)
            #expect(EgressPolicyStore.load(bundle: bundle) == EgressPolicy.base(for: distribution))
            #expect(try mode(bundle.egressPolicyURL) == 0o600)
        }
    }

    /// On an Intel Mac a new VM is x86_64, has no Rosetta in its seed or config, and Ubuntu's
    /// base list has no `ports.ubuntu.com`.
    @Test func intelFactoryWritesX86AndNoRosetta() throws {
        let env = try Env()
        defer { env.cleanup() }
        let recorder = NetworkConfigRecorder()
        var request = try env.request(disk: 4 * mib)
        request.distribution = .ubuntu2604
        let bundle = try VMFactory(paths: env.paths, runner: recorder, host: .intel).createLinux(request)
        let config = try bundle.readConfig()
        #expect(config.architecture == .x86_64)
        #expect(config.guestRegistersRosetta == false)
        let userData = try #require(recorder.userData)
        #expect(!userData.contains(RosettaSupport.unitName))
        #expect(!userData.contains("rosetta"))
        #expect(EgressPolicyStore.load(bundle: bundle) == EgressPolicy.base(for: .ubuntu2604, architecture: .x86_64))
        #expect(EgressPolicyStore.load(bundle: bundle)?.allows("ports.ubuntu.com") == false)
    }

    @Test func appleSiliconFactoryKeepsRosettaInTheSeed() throws {
        let env = try Env()
        defer { env.cleanup() }
        let recorder = NetworkConfigRecorder()
        let bundle = try VMFactory(paths: env.paths, runner: recorder, host: .appleSilicon)
            .createLinux(try env.request(disk: 4 * mib))
        #expect(try bundle.readConfig().guestRegistersRosetta == true)
        #expect(try #require(recorder.userData).contains(RosettaSupport.unitName))
    }

    /// #33: a new VM that asks for USB gets the USB controller, and a Debian one also the generic
    /// kernel (the cloud kernel has no USB) and a reboot into it; without the request, neither.
    @Test(arguments: [LinuxDistribution.debian13, .ubuntu2604])
    func usbAtCreation(_ distribution: LinuxDistribution) throws {
        let env = try Env()
        defer { env.cleanup() }
        let recorder = NetworkConfigRecorder()
        let factory = VMFactory(paths: env.paths, runner: recorder, host: .appleSilicon)
        var request = try env.request(disk: 4 * mib)
        request.distribution = distribution
        request.usbPassthrough = true
        #expect(try factory.createLinux(request).readConfig().usbPassthrough)
        let userData = try #require(recorder.userData)
        let debian = distribution == .debian13
        #expect(userData.contains("  - path: \(GuestUSBKernel.path)\n") == debian)
        #expect(userData.contains("  - [\(GuestUSBKernel.path)]") == debian)
        #expect(userData.contains(GuestUSBKernel.powerState) == debian)

        let plain = try factory.createLinux(try env.request(name: "vm2", disk: 4 * mib))
        #expect(try !plain.readConfig().usbPassthrough)
        #expect(try !#require(recorder.userData).contains(GuestUSBKernel.path))
    }

    /// The script swaps the kernels without a question, and cloud-init reboots only once the
    /// running (cloud) kernel is gone.
    @Test func usbKernelScript() {
        let script = GuestUSBKernel.content
        #expect(script.hasPrefix("#!/bin/sh\n"))
        #expect(script.contains("set -e\n"))
        #expect(script.contains("echo 'linux-base linux-base/removing-running-kernel boolean false' | debconf-set-selections\n"))
        #expect(script.contains("apt-get install -y linux-image-arm64\n"))
        #expect(script.contains("apt-get purge -y 'linux-image-*cloud*'\n"))
        #expect(GuestUSBKernel.powerState.contains("mode: reboot"))
        #expect(GuestUSBKernel.powerState.contains("condition: \"test ! -e /boot/vmlinuz-$(uname -r)\""))
    }

    /// The new VM's seed points the guest clock at the base list's time server.
    @Test func newVMSyncsTimeWithTheBaseListServer() throws {
        let env = try Env()
        defer { env.cleanup() }
        let recorder = NetworkConfigRecorder()
        _ = try VMFactory(paths: env.paths, runner: recorder, host: .appleSilicon).createLinux(try env.request(disk: 4 * mib))
        let userData = try #require(recorder.userData)
        #expect(userData.contains("/etc/systemd/timesyncd.conf.d/nido.conf"))
        #expect(userData.contains("[systemctl, restart, systemd-timesyncd.service]"))
        #expect(userData.contains(GuestTimeSync.holdBootCommand))
        // Debian too: no apt SRV lookups, but none of Ubuntu's masks.
        #expect(userData.contains("  - path: \(GuestAptSRV.path)\n"))
        #expect(userData.contains("  - path: \(GuestAptListChanges.path)\n"))
        #expect(!userData.contains("nido-ubuntu-quiet"))
    }

    @Test func diskSmallerThanImageIsRejectedWithoutBundle() throws {
        let env = try Env()
        defer { env.cleanup() }
        let factory = VMFactory(paths: env.paths, runner: SeedRunner(status: 0), host: .appleSilicon)
        let req = try env.request(disk: mib / 2)
        #expect(throws: NidoError.self) { try factory.createLinux(req) }
        do { _ = try factory.createLinux(req) } catch let e as NidoError {
            guard case .invalidResources = e else { Issue.record("wrong error \(e)"); return }
        }
        #expect(!FileManager.default.fileExists(atPath: env.paths.bundleURL(for: req.name).path))
    }

    @Test func failingRunnerLeavesNoBundle() throws {
        let env = try Env()
        defer { env.cleanup() }
        let factory = VMFactory(paths: env.paths, runner: SeedRunner(status: 1), host: .appleSilicon)
        let req = try env.request(disk: 4 * mib)
        #expect(throws: NidoError.processFailed(executable: "/usr/bin/hdiutil", status: 1)) {
            try factory.createLinux(req)
        }
        #expect(!FileManager.default.fileExists(atPath: env.paths.bundleURL(for: req.name).path))
    }

    @Test func invalidKeyAndMissingImageCreateNothing() throws {
        let env = try Env()
        defer { env.cleanup() }
        let factory = VMFactory(paths: env.paths, runner: SeedRunner(status: 0), host: .appleSilicon)
        let badKey = try env.request(disk: 4 * mib, key: "nope")
        #expect(throws: NidoError.invalidPublicKey) { try factory.createLinux(badKey) }
        let missing = env.tmp.appendingPathComponent("missing.img")
        let noImage = try env.request(disk: 4 * mib, image: missing)
        #expect(throws: NidoError.notFound(missing.path)) { try factory.createLinux(noImage) }
        #expect(!FileManager.default.fileExists(atPath: env.paths.bundleURL(for: noImage.name).path))
    }

    @Test func symlinkedImageIsRejected() throws {
        let env = try Env()
        defer { env.cleanup() }
        let link = env.tmp.appendingPathComponent("link.img")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: env.image)
        let factory = VMFactory(paths: env.paths, runner: SeedRunner(status: 0), host: .appleSilicon)
        let req = try env.request(disk: 4 * mib, image: link)
        #expect(throws: NidoError.notFound(link.path)) { try factory.createLinux(req) }
    }
}

// MARK: - Ubuntu

extension VMFactoryTests {
    /// An Ubuntu VM from a qcow2 base image: the disk is the converted raw grown to `diskBytes`,
    /// the config records the distribution, the controlled network starts from the Ubuntu base
    /// list, and the seed pins chrony (26.04) to the base list's time server.
    @Test func ubuntuVMFromQcow2() throws {
        let env = try Env()
        defer { env.cleanup() }
        let qcow2 = env.tmp.appendingPathComponent("ubuntu.img")
        try Data(Qcow2ImageTests.Fixture().bytes()).write(to: qcow2)
        var request = try env.request(disk: 4 * mib, image: qcow2)
        request.distribution = .ubuntu2604
        let recorder = NetworkConfigRecorder()
        let bundle = try VMFactory(paths: env.paths, runner: recorder, host: .appleSilicon).createLinux(request)

        let disk = try FileHandle(forReadingFrom: bundle.diskURL)
        defer { try? disk.close() }
        let head = try #require(try disk.read(upToCount: 1024))
        #expect(head.prefix(512).allSatisfy { $0 == UInt8(ascii: "A") })
        #expect(head.suffix(512).allSatisfy { $0 == UInt8(ascii: "B") })
        #expect(try disk.seekToEnd() == 4 * mib)
        #expect(try mode(bundle.diskURL) == 0o600)

        let config = try bundle.readConfig()
        #expect(config.distribution == .ubuntu2604)
        #expect(EgressPolicyStore.load(bundle: bundle) == EgressPolicy.ubuntuBase)
        let userData = try #require(recorder.userData)
        #expect(userData.contains(GuestTimeSync.chronyPath))
        #expect(userData.contains("[systemctl, restart, chrony.service]"))
        #expect(userData.contains(GuestTimeSync.chronyHoldBootCommand))
        #expect(!userData.contains("timesyncd"))
    }

    /// Ubuntu 24.04 still runs systemd-timesyncd.
    @Test func ubuntu2404KeepsTimesyncd() throws {
        let env = try Env()
        defer { env.cleanup() }
        var request = try env.request(disk: 4 * mib)
        request.distribution = .ubuntu2404
        let recorder = NetworkConfigRecorder()
        let bundle = try VMFactory(paths: env.paths, runner: recorder, host: .appleSilicon).createLinux(request)
        #expect(try bundle.readConfig().distribution == .ubuntu2404)
        let userData = try #require(recorder.userData)
        #expect(userData.contains(GuestTimeSync.holdBootCommand))
        #expect(!userData.contains("chrony"))
        #expect(userData.contains(UbuntuQuiet.bootCommand))
    }

    /// Fedora: chronyd pinned to the time server, dnf on the fixed mirror, the Fedora base list,
    /// nothing of apt or Ubuntu.
    @Test func fedoraSeedAndBaseList() throws {
        let env = try Env()
        defer { env.cleanup() }
        var request = try env.request(disk: 4 * mib)
        request.distribution = .fedora45
        let recorder = NetworkConfigRecorder()
        let bundle = try VMFactory(paths: env.paths, runner: recorder, host: .appleSilicon).createLinux(request)
        #expect(try bundle.readConfig().distribution == .fedora45)
        #expect(EgressPolicyStore.load(bundle: bundle) == EgressPolicy.fedoraBase)
        #expect(EgressPolicy.fedoraBase.allow.map(\.description) == [
            "mirrors.kernel.org", "registry.ollama.ai",
            "dd20bb891979d25aebc8bec07b2b3bbc.r2.cloudflarestorage.com", "time.cloudflare.com",
        ])
        #expect(EgressPolicy.base(for: .fedora45) == EgressPolicy.fedoraBase)
        #expect(!EgressPolicy.fedoraBase.allows("mirrors.fedoraproject.org"))
        let userData = try #require(recorder.userData)
        #expect(userData.contains(GuestTimeSync.fedoraChronyHoldBootCommand))
        #expect(userData.contains("[systemctl, restart, chronyd.service]"))
        #expect(userData.contains(FedoraRepos.path))
        #expect(!userData.contains("timesyncd"))
        #expect(!userData.contains(UbuntuQuiet.bootCommand))
        #expect(!userData.contains("/etc/apt"))
    }

    /// `nido create --iso`: an empty sparse disk, no cloud-init seed, no key, no Guest Tools, a
    /// controlled network with nothing allowed; the ISO's real path is recorded.
    @Test func isoVMHasNoSeedAndAnEmptyDisk() throws {
        let env = try Env()
        defer { env.cleanup() }
        let iso = env.tmp.appendingPathComponent("installer.iso")
        try Data(repeating: 0xCD, count: 4096).write(to: iso)
        let link = env.tmp.appendingPathComponent("link.iso")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: iso)
        let bundle = try VMFactory(paths: env.paths, runner: SeedRunner(status: 0), host: .appleSilicon)
            .createLinuxFromISO(ISOVMRequest(
                name: try VMName("inst"), iso: link, cpuCount: 2, memoryBytes: 2048 * mib, diskBytes: 8 * mib))
        #expect(!FileManager.default.fileExists(atPath: bundle.seedURL.path))
        let config = try bundle.readConfig()
        #expect(config.installerISOPath == (try InstallerMedia.resolve(iso)).path)
        #expect(config.installerISOPath?.hasSuffix("/installer.iso") == true)
        #expect(config.guest == .linux && config.controlledNetwork == true)
        #expect(config.sshPublicKeyPath == nil && config.provisioning == nil && config.guestToolsVersion == nil)
        #expect(!config.guestMountsSharedFolders && !config.guestRegistersRosetta)
        #expect(config.linuxDistribution == nil)
        #expect(EgressPolicyStore.load(bundle: bundle) == EgressPolicy.empty)
        let attrs = try FileManager.default.attributesOfItem(atPath: bundle.diskURL.path)
        #expect((attrs[.size] as? NSNumber)?.uint64Value == 8 * mib)
        #expect(try mode(bundle.diskURL) == 0o600)
        #expect(try Data(contentsOf: bundle.diskURL).allSatisfy { $0 == 0 })
        try bundle.verifyInnerFiles(for: .linux)
    }

    @Test func isoMustBeAnExistingFile() throws {
        let env = try Env()
        defer { env.cleanup() }
        let factory = VMFactory(paths: env.paths, runner: SeedRunner(status: 0), host: .appleSilicon)
        let missing = env.tmp.appendingPathComponent("missing.iso")
        #expect(throws: NidoError.notFound(missing.path)) {
            _ = try factory.createLinuxFromISO(ISOVMRequest(
                name: try VMName("inst"), iso: missing, cpuCount: 2, memoryBytes: 2048 * mib, diskBytes: 8 * mib))
        }
        #expect(throws: NidoError.notFound(env.tmp.path)) {
            _ = try factory.createLinuxFromISO(ISOVMRequest(
                name: try VMName("inst"), iso: env.tmp, cpuCount: 2, memoryBytes: 2048 * mib, diskBytes: 8 * mib))
        }
        #expect(!FileManager.default.fileExists(atPath: env.paths.root.appendingPathComponent("inst.nidovm").path))
    }

    /// The disk is compared with the qcow2's virtual size, not with its file size.
    @Test func qcow2DiskSmallerThanVirtualSizeIsRejectedWithoutBundle() throws {
        let env = try Env()
        defer { env.cleanup() }
        let qcow2 = env.tmp.appendingPathComponent("ubuntu.img")
        var fixture = Qcow2ImageTests.Fixture()
        fixture.virtualSize = 8 * mib
        try Data(fixture.bytes()).write(to: qcow2)
        #expect(throws: NidoError.self) {
            try VMFactory(paths: env.paths, runner: SeedRunner(status: 0), host: .appleSilicon)
                .createLinux(try env.request(disk: 4 * mib, image: qcow2))
        }
        #expect((try? VMBundle.list(paths: env.paths))?.isEmpty ?? true)
    }

    /// A damaged qcow2 leaves no bundle behind.
    @Test func damagedQcow2LeavesNoBundle() throws {
        let env = try Env()
        defer { env.cleanup() }
        let qcow2 = env.tmp.appendingPathComponent("ubuntu.img")
        var fixture = Qcow2ImageTests.Fixture()
        fixture.firstEntry = 1 << 20 | 1 << 63
        try Data(fixture.bytes()).write(to: qcow2)
        #expect(throws: NidoError.unsupportedDiskImage("cluster fuori dal file")) {
            try VMFactory(paths: env.paths, runner: SeedRunner(status: 0), host: .appleSilicon)
                .createLinux(try env.request(disk: 4 * mib, image: qcow2))
        }
        #expect((try? VMBundle.list(paths: env.paths))?.isEmpty ?? true)
    }
}
