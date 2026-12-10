// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What `MacKeySetup.run` found.
public enum MacKeySetupOutcome: Equatable, Sendable {
    /// The key was refused and is now authorized with the account's stored password.
    case authorized
    /// The key already worked: nothing was changed in the guest.
    case alreadyAuthorized
    /// The key is not authorized; the words point to the Terminal Access panel. The VM goes on.
    case failed(String)
}

/// After the first start of a macOS VM made with its account but without agent access (#11):
/// waits for Remote Login, tries Nido's key, and when the guest refuses it authorizes it with
/// the account's password stored in the Keychain (`GuestSSH.authorizeNidoKey`), so `nido ssh`
/// works without Nido Agent. Never asks for a password and never installs anything: a password
/// that is missing or refused is a `.failed` outcome pointing to Terminal Access, where the key
/// can be typed into the guest. A command with the key that worked is recorded
/// (`VMConfig.sshSucceeded`), as `nido ssh` and `MacAgentSetup` do.
///
/// Only on the controlled network: there the Mac reaches the guest through `127.0.0.1` and a
/// `gvproxy` that serves this VM alone. On Apple's NAT another VM on the subnet could answer at
/// the guest's address first and take the password (docs/SECURITY.md, first-use host-key trust),
/// so no password login is tried at all and the words point to Terminal Access.
public struct MacKeySetup: Sendable {
    private let vm: String
    private let controlledNetwork: Bool
    private let vmID: UUID
    private let ssh: GuestSSH
    private let reach: @Sendable () throws -> MacAgentSetup.SSHReach
    private let passwords: any GuestPasswordStore
    private let askpass: URL?
    private let waitForRemoteLogin: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let sleep: @Sendable (Duration) async throws -> Void
    private let recordKeyLogin: @Sendable () -> Void
    private let authorize: @Sendable (GuestPassword, URL) async throws -> Void

    /// - Parameters:
    ///   - reach: resolves and probes the guest's SSH endpoint (as `MacAgentSetup`).
    ///   - waitForRemoteLogin: how long Remote Login is waited for (a first boot takes minutes).
    ///   - authorize: the key authorization (a seam for tests); nil is `GuestSSH.authorizeNidoKey`.
    public init(
        bundle: VMBundle, config: VMConfig, ssh: GuestSSH,
        reach: @escaping @Sendable () throws -> MacAgentSetup.SSHReach,
        passwords: any GuestPasswordStore, askpass: URL?, waitForRemoteLogin: Duration,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        authorize: (@Sendable (GuestPassword, URL) async throws -> Void)? = nil
    ) {
        vm = config.name.rawValue
        vmID = config.id
        controlledNetwork = config.controlledNetwork == true
        self.ssh = ssh
        self.reach = reach
        self.passwords = passwords
        self.askpass = askpass
        self.waitForRemoteLogin = waitForRemoteLogin
        self.now = now
        self.sleep = sleep
        recordKeyLogin = {
            guard (try? bundle.readConfig())?.sshSucceeded != true else { return }
            _ = try? bundle.updateConfig { $0.sshSucceeded = true }
        }
        self.authorize = authorize ?? { password, askpass in
            try await ssh.authorizeNidoKey(password: password, askpass: askpass)
        }
    }

    /// The setup of a running macOS `bundle`, with the Keychain's passwords and `nido` as askpass.
    public static func live(
        bundle: VMBundle, config: VMConfig,
        passwords: any GuestPasswordStore = KeychainGuestPasswordStore(), waitForRemoteLogin: Duration
    ) throws -> MacKeySetup {
        guard config.guest == .macos else { throw MacAgentSetupError.notForLinux }
        guard BundleLock.holder(bundle) != nil else { throw NidoError.notRunning(config.name.rawValue) }
        let probe = PortProbe.remoteLogin(controlledNetwork: config.controlledNetwork == true)
        return MacKeySetup(
            bundle: bundle, config: config,
            ssh: GuestSSH(bundle: bundle, config: config, runner: SystemProcessRunner()),
            reach: {
                try MacAgentSetup.sshReach(
                    resolve: { try VMControl.resolveSSH(bundle: bundle, leasesURL: DHCPLeases.defaultURL) },
                    probe: probe)
            },
            passwords: passwords, askpass: Askpass.executable(), waitForRemoteLogin: waitForRemoteLogin)
    }

    /// Runs it. Throws only `CancellationError` (the VM stopped); every other failure is `.failed`.
    public func run() async throws -> MacKeySetupOutcome {
        guard controlledNetwork else { return .failed(Self.appleNATMessage(vm: vm)) }
        let deadline = now().advanced(by: waitForRemoteLogin)
        while (try? reach()) != .open {
            guard now() < deadline else { return .failed(Self.remoteLoginMessage(vm: vm)) }
            try await sleep(.seconds(2))
            try Task.checkCancellation()
        }
        do {
            _ = try await ssh.run(.readMacLoginState, timeout: .seconds(30))
            recordKeyLogin()
            return .alreadyAuthorized
        } catch GuestSSHError.keyUnavailable {
            // Refused: authorized below with the stored password.
        } catch {
            try Task.checkCancellation()
            return .failed(Self.otherMessage(vm: vm, detail: error.localizedDescription))
        }
        try Task.checkCancellation()
        do {
            guard let password = try passwords.read(vm: vmID) else {
                return .failed(Self.missingPasswordMessage(vm: vm))
            }
            guard let askpass else { throw MacAgentSetupError.askpassMissing }
            try await authorize(password, askpass)
            _ = try await ssh.run(.readMacLoginState, timeout: .seconds(30))
            recordKeyLogin()
            return .authorized
        } catch GuestSSHError.passwordRejected {
            return .failed(Self.refusedPasswordMessage(vm: vm))
        } catch {
            try Task.checkCancellation()
            return .failed(Self.otherMessage(vm: vm, detail: error.localizedDescription))
        }
    }

    /// The line to show for `outcome`; nil when there is nothing to say (the key already worked).
    public static func line(_ outcome: MacKeySetupOutcome, vm: String) -> String? {
        switch outcome {
        case .authorized: MacAgentSetupEvent.keyAuthorized.line(vm: vm)
        case .alreadyAuthorized: nil
        case .failed(let message): message
        }
    }

    public static func appleNATMessage(vm: String) -> String {
        L10n.string("\(vm) is on Apple’s NAT, where Nido doesn’t send the account’s password: authorize Nido’s key from Terminal Access in the VM’s window.")
    }

    public static func missingPasswordMessage(vm: String) -> String {
        L10n.string("No password of the account of \(vm) is stored, so Nido couldn’t authorize its key: do it from Terminal Access in the VM’s window.")
    }

    public static func refusedPasswordMessage(vm: String) -> String {
        L10n.string("\(vm) refused the stored password of its account, so Nido couldn’t authorize its key: do it from Terminal Access in the VM’s window.")
    }

    public static func remoteLoginMessage(vm: String) -> String {
        L10n.string("Remote Login in \(vm) didn’t answer, so Nido couldn’t authorize its key: do it from Terminal Access in the VM’s window.")
    }

    public static func otherMessage(vm: String, detail: String) -> String {
        L10n.string("Nido couldn’t authorize its key in \(vm) (\(detail)): do it from Terminal Access in the VM’s window.")
    }
}
