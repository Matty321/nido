// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import NidoCore

@Suite(.italian) struct PortForwardTests {
    /// True when `validate` refuses `forwards` with `.invalidPortForward`.
    private func refused(_ forwards: [PortForward]) -> Bool {
        do {
            try PortForward.validate(forwards)
            return false
        } catch {
            if case .invalidPortForward = error { return true }
            return false
        }
    }

    @Test func acceptsLoopbackForwardsFrom1024() throws {
        try PortForward.validate([])
        try PortForward.validate([
            PortForward(hostPort: 1024, guestPort: 80),
            PortForward(hostPort: 8080, guestPort: 80),
            PortForward(hostPort: 65535, guestPort: 65535),
        ])
    }

    @Test func refusesAMacPortBelow1024() {
        #expect(refused([PortForward(hostPort: 1023, guestPort: 80)]))
        #expect(refused([PortForward(hostPort: 0, guestPort: 80)]))
    }

    @Test func refusesGuestPortZero() {
        #expect(refused([PortForward(hostPort: 8080, guestPort: 0)]))
    }

    @Test func refusesTheSameMacPortTwice() {
        #expect(refused([PortForward(hostPort: 8080, guestPort: 80), PortForward(hostPort: 8080, guestPort: 443)]))
    }

    /// The same guest port on two Mac ports is fine (two names for one server).
    @Test func acceptsOneGuestPortOnTwoMacPorts() throws {
        try PortForward.validate([PortForward(hostPort: 8080, guestPort: 80), PortForward(hostPort: 8081, guestPort: 80)])
    }

    @Test func refusesMoreThanTheMaximum() throws {
        let most = (0..<PortForward.maxCount).map { PortForward(hostPort: UInt16(9000 + $0), guestPort: 80) }
        try PortForward.validate(most)
        #expect(refused(most + [PortForward(hostPort: 9999, guestPort: 80)]))
    }

    @Test func errorSaysWhichPort() {
        do {
            try PortForward.validate([PortForward(hostPort: 80, guestPort: 80)])
            Issue.record("accepted")
        } catch {
            #expect(error.localizedDescription == "inoltro della porta non valido: la porta 80 del Mac è sotto 1024")
        }
    }
}

/// `PortForward.port`: what `nido net forward` and Settings › Network accept as a port.
@Suite struct PortForwardParseTests {
    @Test func acceptsOneToFiveASCIIDigitsUpTo65535() {
        #expect(PortForward.port("8080") == 8080)
        #expect(PortForward.port("0") == 0)  // validate names it
        #expect(PortForward.port("65535") == 65535)
        for text in ["", "65536", "70000", "-1", "+80", " 80", "80 ", "8o", "١٢", "000080"] {
            #expect(PortForward.port(text) == nil, "\(text)")
        }
    }
}
