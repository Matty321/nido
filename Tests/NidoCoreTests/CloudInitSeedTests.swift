// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import Testing
@testable import NidoCore

private let body = "AAAAC3NzaC1lZDI1NTE5AAAAIOO97YvP4YWGQwUFq+UeOnyDKkD29RZ8VdmeuGgPzeS6"
private let validKey = "ssh-ed25519 \(body)"

private final class FakeRunner: ProcessRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(URL, [String])] = []
    let status: Int32
    init(status: Int32 = 0) { self.status = status }
    var calls: [(URL, [String])] { lock.withLock { _calls } }
    func run(executable: URL, arguments: [String]) throws -> ProcessResult {
        lock.withLock { _calls.append((executable, arguments)) }
        if status == 0, arguments.count > 6 {
            FileManager.default.createFile(
                atPath: arguments[6], contents: Data("iso".utf8), attributes: [.posixPermissions: 0o644])
        }
        return ProcessResult(status: status, stdout: Data(), stderr: Data())
    }
}

@Suite(.italian) struct CloudInitSeedTests {
    @Test func acceptsKeyAndDropsComment() throws {
        #expect(try CloudInitSeed.validatePublicKey("\(validKey) user@host") == validKey)
        #expect(try CloudInitSeed.validatePublicKey("  \(validKey)\n") == validKey)
        #expect(try CloudInitSeed.validatePublicKey(validKey) == validKey)
        #expect(try CloudInitSeed.validatePublicKey("\(validKey) My Laptop Key") == validKey)
        #expect(try CloudInitSeed.validatePublicKey("ssh-ed25519\t\(body)\tcomment with\ttabs") == validKey)
    }

    @Test(arguments: [
        "ssh-ed25519 \(body)\nssh-ed25519 \(body)",
        "\(validKey) c\r\nx",
        "\(validKey) c\rx",
        "\(validKey) c\nx",
        "\(validKey)\r\nssh-ed25519 \(body)",
        "ssh-dss \(body)",
        "ssh-ed25519 not*base64!",
        "ssh-ed25519",
        "",
        "ssh-ed25519 ",
        "ssh-rsa \(body)",  // type/body mismatch
        "ssh-ed25519 AAAA",  // too short for wire format
        "ssh-ed25519 \(body)=x",
    ])
    func rejectsInvalidKeys(_ key: String) {
        #expect(throws: NidoError.invalidPublicKey) { try CloudInitSeed.validatePublicKey(key) }
    }

    @Test func userDataIsKeyOnly() {
        let ud = CloudInitSeed.userData(username: "nido", publicKey: validKey)
        #expect(ud.hasPrefix("#cloud-config"))
        #expect(ud.contains("ssh_pwauth: false"))
        #expect(ud.contains("lock_passwd: true"))
        #expect(ud.contains("disable_root: true"))
        #expect(ud.contains("\"\(validKey)\""))
        #expect(!ud.contains("hostname"))
        for bad in ["password", "chpasswd", "plain_text_passwd", "hashed_passwd"] {
            #expect(!ud.contains(bad))
        }
        #expect(ud.range(of: #"^\s*passwd:"#, options: .regularExpression) == nil)
        let re = try! Regex(#"(?m)^\s*passwd:"#)
        #expect(ud.firstMatch(of: re) == nil)
    }

    /// M3b: a first boot cut short (the app quit while cloud-init replaced the SSH host
    /// keys) must not leave the guest without SSH. Every boot, before sshd, `ssh-keygen -A`
    /// creates the host keys that are missing (it never replaces one that exists). Constants only,
    /// in every new Linux seed (with or without a profile) and in every clone's.
    private func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Pinned from the output of the code before the `rosetta` parameter existed.
    @Test func seedWithRosettaUnchanged() {
        let plain = CloudInitSeed.userData(username: "nido", publicKey: "ssh-ed25519 AAAA", rosetta: true)
        #expect(sha256(plain) == "bc28675f39f2f737da1fa732cc5b4efff639cd65fc32e31e66f6f63fedea8cdb")
        let full = CloudInitSeed.userData(
            username: "nido", publicKey: "ssh-ed25519 AAAA", profile: .standard, pinnedTimeServer: true,
            timeClient: .chrony, quietUbuntu: true, aptQuiet: true, rosetta: true)
        #expect(sha256(full) == "7e3d1e06a55e4f8e44a3e8606ba06e15ac2653614bf08c34a374ee71029ddac3")
        #expect(CloudInitSeed.userData(username: "nido", publicKey: "ssh-ed25519 AAAA") == plain)
    }

    /// Fedora: the essential packages under their Fedora names, installed by cloud-init's
    /// package module, which runs dnf there; dnf pointed at one fixed mirror (no metalink: dnf5
    /// ignores the baseurl of a repository with one) and the openh264 repository off; nothing of apt or
    /// Debian's boot loader; key-only login as everywhere.
    @Test func fedoraSeedUsesDnfAndNoApt() throws {
        let ud = CloudInitSeed.userData(
            username: "nido", publicKey: validKey, profile: .standard, pinnedTimeServer: true,
            timeClient: .chronyd, fedora: true)
        _ = try MiniYAML.parse(ud)
        #expect(ud.contains("package_update: true\npackages:\n"))
        for name in ProvisioningProfile.fedoraPackages { #expect(ud.contains("  - \(name)\n")) }
        for name in ["python3-venv", "iproute2", "procps\n"] { #expect(!ud.contains("  - \(name)")) }
        #expect(!ProvisioningProfile.packages.contains("procps-ng"))
        // The repositories: a write_files entry for dnf5's override directory.
        #expect(ud.contains("  - path: \(FedoraRepos.path)\n"))
        #expect(ud.contains(Data(FedoraRepos.content.utf8).base64EncodedString()))
        #expect(FedoraRepos.content.contains(
            "[fedora]\nbaseurl=https://mirrors.kernel.org/fedora/releases/$releasever/Everything/$basearch/os/\nmetalink=\n"))
        #expect(FedoraRepos.content.contains(
            "[updates]\nbaseurl=https://mirrors.kernel.org/fedora/updates/$releasever/Everything/$basearch/\nmetalink=\n"))
        #expect(FedoraRepos.content.contains("[fedora-cisco-openh264]\nenabled=0\n"))
        // No apt, no update-grub, no debconf: the panic settings go through grubby.
        for debian in ["/etc/apt", "apt-get", "apt.conf", "update-grub", "debconf", "grub.d", "timesyncd"] {
            #expect(!ud.contains(debian), "\(debian)")
        }
        #expect(ud.contains(GuestPanicSettings.fedoraKernelCommand))
        #expect(ud.contains("[sysctl, --system]"))
        #expect(ud.contains(GuestPanicSettings.sysctlPath))
        // chronyd, Fedora's own NTP client, asks only the time server.
        #expect(ud.contains(GuestTimeSync.fedoraChronyHoldBootCommand))
        #expect(ud.contains("[systemctl, restart, chronyd.service]"))
        #expect(ud.contains(GuestTimeSync.chronyPath))
        // Key-only, as every seed.
        #expect(ud.contains("ssh_pwauth: false") && ud.contains("lock_passwd: true") && ud.contains("disable_root: true"))
        for bad in ["password", "chpasswd", "plain_text_passwd", "hashed_passwd"] { #expect(!ud.contains(bad)) }
        // Without packages the repositories are still set: a later dnf works on the controlled network.
        let bare = CloudInitSeed.userData(username: "nido", publicKey: validKey, fedora: true)
        #expect(bare.contains(FedoraRepos.path) && !bare.contains("packages:"))
        #expect(!CloudInitSeed.userData(username: "nido", publicKey: validKey).contains(FedoraRepos.path))
    }

    /// chronyd on Fedora: its pool lines in chrony.conf commented out, the directory of
    /// `nido.sources` added, the SELinux label put back; constants only.
    @Test func fedoraChronyHold() {
        let hold = GuestTimeSync.fedoraChronyHoldBootCommand
        #expect(hold.hasPrefix("[cloud-init-per, instance, nido-timesync-hold, sh, -c, '"))
        #expect(hold.contains("systemctl stop chronyd.service"))
        #expect(hold.contains("/etc/chrony.conf"))
        #expect(hold.contains("sourcedir /etc/chrony/sources.d"))
        #expect(hold.contains("restorecon"))
        #expect(GuestTimeSync.Client.chronyd.path == GuestTimeSync.chronyPath)
        #expect(GuestTimeSync.Client.chronyd.command == ["systemctl", "restart", "chronyd.service"])
        #expect(LinuxDistribution.fedora45.timeClient == .chronyd)
        #expect(LinuxDistribution.fedora45.isFedora && !LinuxDistribution.ubuntu2604.isFedora)
    }

    @Test func seedWithoutRosetta() throws {
        let ud = CloudInitSeed.userData(username: "nido", publicKey: validKey, rosetta: false)
        #expect(!ud.contains(RosettaSupport.unitName))
        #expect(!ud.contains(RosettaSupport.binfmtConfigPath))
        #expect(!ud.contains("rosetta"))
        #expect(ud.contains(SharedFolder.unitName))
        #expect(ud.contains("[systemctl, enable, --now, \(SharedFolder.unitName)]"))
        _ = try MiniYAML.parse(ud)
    }

    @Test func seedRegeneratesMissingHostKeys() throws {
        let command = CloudInitSeed.regenerateHostKeysBootCommand
        #expect(command == "[sh, -c, 'command -v ssh-keygen >/dev/null 2>&1 || exit 0; ssh-keygen -A']")
        // A plain `bootcmd` entry (no `cloud-init-per`): it runs at every boot.
        #expect(!command.contains("cloud-init-per"))
        for profile in [ProvisioningProfile.empty, .standard] {
            let text = CloudInitSeed.userData(username: "nido", publicKey: validKey, profile: profile)
            let doc = try MiniYAML.parse(text)
            let items = try #require(doc["bootcmd"]?.items)
            #expect(items.count == 1)
            #expect(items.first?.items?.map(\.text) == ["sh", "-c", "command -v ssh-keygen >/dev/null 2>&1 || exit 0; ssh-keygen -A"])
            #expect(text.components(separatedBy: command).count == 2)
        }
        // Clones (also of a VM made before this change) and clones of templates get it too.
        let old = "#cloud-config\nusers: []\n"
        for clone in [
            CloudInitSeed.userDataForClone(old),
            CloudInitSeed.userDataForClone(CloudInitSeed.userData(username: "nido", publicKey: validKey)),
            CloudInitSeed.userDataForTemplateClone(username: "nido", publicKey: validKey),
        ] {
            let items = try #require(try MiniYAML.parse(clone)["bootcmd"]?.items)
            #expect(items.count == 2)
            #expect(clone.components(separatedBy: command).count == 2)
            #expect(clone.components(separatedBy: CloudInitSeed.newMachineIDBootCommand).count == 2)
        }
    }

    @Test func metaDataNormalizesHostname() throws {
        let id = UUID()
        let md = CloudInitSeed.metaData(instanceID: id, hostname: try VMName("Dev_VM.2"))
        #expect(md == "instance-id: \(id.uuidString.lowercased())\nlocal-hostname: dev-vm-2\n")
    }

    private func tempOutput() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("nido-seed-\(UUID().uuidString).iso")
    }

    @Test func buildISOInvokesHdiutilExactly() throws {
        let runner = FakeRunner()
        let out = tempOutput()
        defer { try? FileManager.default.removeItem(at: out) }
        try CloudInitSeed.buildISO(at: out, userData: "u", metaData: "m", runner: runner)
        let mode = (try FileManager.default.attributesOfItem(atPath: out.path)[.posixPermissions] as! NSNumber).intValue
        #expect(mode == 0o600)
        let call = try #require(runner.calls.first)
        #expect(call.0.path == "/usr/bin/hdiutil")
        let args = call.1
        #expect(args.count == 8)
        #expect(Array(args.prefix(6)) == ["makehybrid", "-iso", "-joliet", "-default-volume-name", "cidata", "-o"])
        #expect(args[6] == out.path)
        // temp dir removed afterwards
        #expect(!FileManager.default.fileExists(atPath: args[7]))
    }

    @Test func buildISOStagesFilesPrivately() throws {
        final class Inspector: ProcessRunner, @unchecked Sendable {
            nonisolated(unsafe) var seen: [String: (String, Int)] = [:]
            nonisolated(unsafe) var dirMode = 0
            func run(executable: URL, arguments: [String]) throws -> ProcessResult {
                let dir = arguments[7]
                let fm = FileManager.default
                dirMode = (try fm.attributesOfItem(atPath: dir)[.posixPermissions] as! NSNumber).intValue
                for f in ["user-data", "meta-data"] {
                    let p = dir + "/" + f
                    seen[f] = (
                        try String(contentsOfFile: p, encoding: .utf8),
                        (try fm.attributesOfItem(atPath: p)[.posixPermissions] as! NSNumber).intValue)
                }
                fm.createFile(atPath: arguments[6], contents: Data("iso".utf8), attributes: [.posixPermissions: 0o644])
                return ProcessResult(status: 0, stdout: Data(), stderr: Data())
            }
        }
        let r = Inspector()
        let out = tempOutput()
        defer { try? FileManager.default.removeItem(at: out) }
        try CloudInitSeed.buildISO(at: out, userData: "UD", metaData: "MD", runner: r)
        #expect(r.dirMode == 0o700)
        #expect(r.seen["user-data"]?.0 == "UD" && r.seen["user-data"]?.1 == 0o600)
        #expect(r.seen["meta-data"]?.0 == "MD" && r.seen["meta-data"]?.1 == 0o600)
    }

    @Test func networkConfigUsesMACAsDHCPIdentifier() throws {
        let nc = try CloudInitSeed.networkConfig(macAddress: "7A:80:2E:82:30:A5")
        #expect(nc == """
            version: 2
            ethernets:
              primary:
                match:
                  macaddress: "7a:80:2e:82:30:a5"
                dhcp4: true
                dhcp-identifier: mac

            """)
    }

    @Test(arguments: ["", "7a:80:2e:82:30", "7a:80:2e:82:30:a5:00", "7a-80-2e-82-30-a5", "7a:80:2e:82:30:g5",
                      "7a:80:2e:82:30:a5\"\nversion: 1"])
    func networkConfigRejectsInvalidMAC(_ mac: String) {
        #expect(throws: NidoError.invalidResources("indirizzo MAC non valido")) {
            try CloudInitSeed.networkConfig(macAddress: mac)
        }
    }

    @Test func buildISOStagesNetworkConfigWhenGiven() throws {
        final class Inspector: ProcessRunner, @unchecked Sendable {
            nonisolated(unsafe) var files: [String] = []
            nonisolated(unsafe) var network: (String, Int)?
            func run(executable: URL, arguments: [String]) throws -> ProcessResult {
                let dir = arguments[7]
                let fm = FileManager.default
                files = try fm.contentsOfDirectory(atPath: dir).sorted()
                let p = dir + "/network-config"
                network = (
                    try String(contentsOfFile: p, encoding: .utf8),
                    (try fm.attributesOfItem(atPath: p)[.posixPermissions] as! NSNumber).intValue)
                fm.createFile(atPath: arguments[6], contents: Data("iso".utf8), attributes: [.posixPermissions: 0o644])
                return ProcessResult(status: 0, stdout: Data(), stderr: Data())
            }
        }
        let r = Inspector()
        let out = tempOutput()
        defer { try? FileManager.default.removeItem(at: out) }
        try CloudInitSeed.buildISO(at: out, userData: "UD", metaData: "MD", networkConfig: "NC", runner: r)
        #expect(r.files == ["meta-data", "network-config", "user-data"])
        #expect(r.network?.0 == "NC" && r.network?.1 == 0o600)
    }

    @Test func buildISOFailureMapsToProcessFailedAndCleansUp() {
        let runner = FakeRunner(status: 3)
        #expect(throws: NidoError.processFailed(executable: "/usr/bin/hdiutil", status: 3)) {
            try CloudInitSeed.buildISO(at: tempOutput(), userData: "u", metaData: "m", runner: runner)
        }
        if let dir = runner.calls.first?.1.last {
            #expect(!FileManager.default.fileExists(atPath: dir))
        }
    }

    @Test func buildISORefusesExistingOutput() throws {
        let out = tempOutput()
        try Data("x".utf8).write(to: out)
        defer { try? FileManager.default.removeItem(at: out) }
        let runner = FakeRunner()
        #expect(throws: NidoError.alreadyExists(out.path)) {
            try CloudInitSeed.buildISO(at: out, userData: "u", metaData: "m", runner: runner)
        }
        #expect(runner.calls.isEmpty)
    }

    @Test func systemRunnerRejectsBadExecutables() {
        let r = SystemProcessRunner()
        #expect(throws: NidoError.processFailed(executable: "relative/tool", status: -1)) {
            try r.run(executable: URL(string: "relative/tool")!, arguments: [])
        }
        #expect(throws: NidoError.processFailed(executable: "/nonexistent/tool", status: -1)) {
            try r.run(executable: URL(fileURLWithPath: "/nonexistent/tool"), arguments: [])
        }
    }

    @Test func systemRunnerCapturesLargeOutput() throws {
        let r = SystemProcessRunner()
        let big = try r.run(executable: URL(fileURLWithPath: "/usr/bin/head"), arguments: ["-c", "300000", "/dev/zero"])
        #expect(big.status == 0)
        #expect(big.stdout.count == 300000)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil")))
    func realHdiutilBuildsISO() throws {
        let out = tempOutput()
        defer { try? FileManager.default.removeItem(at: out) }
        let ud = CloudInitSeed.userData(username: "nido", publicKey: validKey)
        let md = CloudInitSeed.metaData(instanceID: UUID(), hostname: try VMName("vm1"))
        try CloudInitSeed.buildISO(at: out, userData: ud, metaData: md, runner: SystemProcessRunner())
        let size = (try FileManager.default.attributesOfItem(atPath: out.path)[.size] as! NSNumber).intValue
        #expect(size > 0)
        let mode = (try FileManager.default.attributesOfItem(atPath: out.path)[.posixPermissions] as! NSNumber).intValue
        #expect(mode == 0o600)
    }
}
