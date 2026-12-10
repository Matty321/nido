// SPDX-License-Identifier: Apache-2.0
import Foundation
import Synchronization
import Testing
@testable import NidoCore

/// #11: a macOS VM made with its account but without agent access gets Nido's key authorized
/// after its first start, with the account's password from the Keychain, without Nido Agent.
@Suite(.italian) struct MacKeySetupTests {
    private final class Counter: @unchecked Sendable {
        private let value = Mutex(0)
        func add() { value.withLock { $0 += 1 } }
        var count: Int { value.withLock { $0 } }
    }

    private struct Rig {
        let fx: GuestFixture
        let runner: ScriptedRunner
        let authorized = Counter()
        func cleanup() { fx.cleanup() }
        var sshSucceeded: Bool { (try? fx.bundle.readConfig().sshSucceeded) == true }
    }

    /// `refusals`: the first n ssh commands fail as a refused key, then they work; `key` refuses all.
    /// The VM is on the controlled network, as every macOS VM made since 0.6.0.
    private func rig(refusals: Int = 0, key: Bool = false) throws -> Rig {
        let remaining = Mutex(refusals)
        let runner = ScriptedRunner { _ in
            if key || remaining.withLock({ n in n > 0 ? { n -= 1; return true }() : false }) {
                return result(255, err: "Permission denied (publickey,password,keyboard-interactive).")
            }
            return result(0, out: "filevault=off\nautologin=nido\n")
        }
        let fx = try GuestFixture()
        _ = try fx.bundle.updateConfig { $0.controlledNetwork = true }
        return Rig(fx: fx, runner: runner)
    }

    private func pw() throws -> GuestPassword { try #require(GuestPassword("abcde-fghjk-mnpqr-stuvw")) }

    private func setup(
        _ rig: Rig, passwords: any GuestPasswordStore, reach: @escaping @Sendable () throws -> MacAgentSetup.SSHReach = { .open },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        authorize: (@Sendable (GuestPassword, URL) async throws -> Void)? = nil
    ) throws -> MacKeySetup {
        let config = try rig.fx.bundle.readConfig()
        let counter = rig.authorized
        return MacKeySetup(
            bundle: rig.fx.bundle, config: config, ssh: try rig.fx.ssh(rig.runner), reach: reach,
            passwords: passwords, askpass: URL(fileURLWithPath: "/usr/bin/true"),
            waitForRemoteLogin: .seconds(600), now: now, sleep: { _ in },
            authorize: { password, askpass in
                counter.add()
                try await authorize?(password, askpass)
            })
    }

    private func store(_ password: GuestPassword?, _ rig: Rig) throws -> MemoryGuestPasswordStore {
        let store = MemoryGuestPasswordStore()
        if let password { try store.save(password, vm: try rig.fx.bundle.readConfig().id) }
        return store
    }

    @Test func refusedKeyIsAuthorizedOnceWithTheStoredPassword() async throws {
        let r = try rig(refusals: 1); defer { r.cleanup() }
        let outcome = try await setup(r, passwords: try store(try pw(), r)).run()
        #expect(outcome == .authorized)
        #expect(r.authorized.count == 1)
        #expect(r.sshSucceeded)
        #expect(MacKeySetup.line(outcome, vm: "gs") == L10n.string("Nido’s key is now authorized in \("gs")."))
    }

    @Test func aKeyThatWorksIsLeftAlone() async throws {
        let r = try rig(); defer { r.cleanup() }
        let outcome = try await setup(r, passwords: try store(nil, r)).run()
        #expect(outcome == .alreadyAuthorized)
        #expect(r.authorized.count == 0)
        #expect(r.sshSucceeded)
        #expect(MacKeySetup.line(outcome, vm: "gs") == nil)
    }

    /// No password stored, or refused: the start goes on, the words point to Terminal Access.
    @Test func missingOrRefusedPasswordPointsToTerminalAccess() async throws {
        let r = try rig(key: true); defer { r.cleanup() }
        let missing = try await setup(r, passwords: try store(nil, r)).run()
        #expect(missing == .failed(MacKeySetup.missingPasswordMessage(vm: "gs")))
        #expect(r.authorized.count == 0)

        let refused = try await setup(r, passwords: try store(try pw(), r), authorize: { _, _ in
            throw GuestSSHError.passwordRejected(user: "nido", vm: "gs")
        }).run()
        #expect(refused == .failed(MacKeySetup.refusedPasswordMessage(vm: "gs")))
        #expect(!r.sshSucceeded)
        #expect(MacKeySetup.refusedPasswordMessage(vm: "gs").contains("Accesso da terminale"))
        #expect(MacKeySetup.missingPasswordMessage(vm: "gs").contains("Accesso da terminale"))
    }

    /// Apple's NAT: another VM on the subnet could answer first and take the password, so no
    /// password login at all; the words point to Terminal Access (docs/SECURITY.md).
    @Test func noPasswordLoginOnAppleNAT() async throws {
        let r = try rig(key: true); defer { r.cleanup() }
        _ = try r.fx.bundle.updateConfig { $0.controlledNetwork = false }
        let outcome = try await setup(r, passwords: try store(try pw(), r)).run()
        #expect(outcome == .failed(MacKeySetup.appleNATMessage(vm: "gs")))
        #expect(r.authorized.count == 0 && r.runner.calls.isEmpty)
    }

    /// A provisioned first boot: Remote Login answers only after a while; never at all is a failure.
    @Test func waitsForRemoteLogin() async throws {
        let r = try rig(); defer { r.cleanup() }
        let answers = Mutex<[MacAgentSetup.SSHReach]>([.refused, .noAnswer, .open])
        let outcome = try await setup(r, passwords: try store(nil, r), reach: {
            answers.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
        }).run()
        #expect(outcome == .alreadyAuthorized)

        let start = ContinuousClock.now
        let clock = Mutex(start)
        let never = try await setup(r, passwords: try store(nil, r), reach: { .refused }, now: {
            clock.withLock { $0 = $0.advanced(by: .seconds(30)); return $0 }
        }).run()
        #expect(never == .failed(MacKeySetup.remoteLoginMessage(vm: "gs")))
    }
}
