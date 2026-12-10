// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation
import Synchronization
import Testing
@testable import NidoCore

/// A private network without vmnet: what the relay writes, and frames to hand it.
private final class FakeLink: PrivateLink, @unchecked Sendable {
    let maxPacketSize = 1514
    private let state = Mutex<(written: [[UInt8]], waiting: [[UInt8]], stopped: Bool)>(([], [], false))
    private var handler: (() -> Void)?
    private var queue: DispatchQueue?

    var written: [[UInt8]] { state.withLock { $0.written } }
    var stopped: Bool { state.withLock { $0.stopped } }

    func attach(_ queue: DispatchQueue) { self.queue = queue }

    /// A frame arrives from the network.
    func deliver(_ frame: [UInt8]) {
        state.withLock { $0.waiting.append(frame) }
        queue?.async { self.handler?() }
    }

    func onPacketsAvailable(_ handler: @escaping () -> Void) { self.handler = handler }

    func read(into buffers: [UnsafeMutableRawBufferPointer]) -> [Int] {
        let frames = state.withLock { state -> [[UInt8]] in
            let taken = Array(state.waiting.prefix(buffers.count))
            state.waiting.removeFirst(taken.count)
            return taken
        }
        return frames.enumerated().map { index, frame in
            buffers[index].copyBytes(from: frame)
            return frame.count
        }
    }

    func write(_ frames: [UnsafeRawBufferPointer]) {
        state.withLock { $0.written += frames.map { Array($0) } }
    }

    func stop() { state.withLock { $0.stopped = true } }
}

@Suite struct PrivateNetworkRelayTests {
    static let mac: [UInt8] = [0x02, 0x6e, 0x69, 0x64, 0x6f, 0x03]
    static let other: [UInt8] = [0x02, 0x6e, 0x69, 0x64, 0x6f, 0x04]
    static let broadcast: [UInt8] = [0xff, 0xff, 0xff, 0xff, 0xff, 0xff]
    static let member = PrivateNetworkMember(address: "10.97.0.3", macAddress: "02:6E:69:64:6F:03")!

    static func frame(to destination: [UInt8], from source: [UInt8], _ payload: String = "nido") -> [UInt8] {
        destination + source + [0x88, 0xb5] + Array(payload.utf8)
    }

    private func relay(_ link: FakeLink) throws -> PrivateNetworkRelay {
        try PrivateNetworkRelay(network: UUID(), member: Self.member, options: .init { _, queue in
            link.attach(queue)
            return link
        })
    }

    private func sendFromGuest(_ relay: PrivateNetworkRelay, _ frame: [UInt8]) {
        _ = frame.withUnsafeBytes { send(relay.guestHandle.fileDescriptor, $0.baseAddress, $0.count, 0) }
    }

    /// What reached the guest within `wait`.
    private func receivedByGuest(_ relay: PrivateNetworkRelay, wait: TimeInterval = 0.3) -> [[UInt8]] {
        let fd = relay.guestHandle.fileDescriptor
        var frames: [[UInt8]] = []
        let deadline = Date().addingTimeInterval(wait)
        var buffer = [UInt8](repeating: 0, count: 2048)
        while Date() < deadline {
            let count = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
            if count > 0 { frames.append(Array(buffer[0..<count])) } else { usleep(10_000) }
        }
        return frames
    }

    private func waitFor(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(2)
        while !condition() && Date() < deadline { usleep(10_000) }
    }

    /// The guest's frames leave only with the card's own MAC as their source.
    @Test func guestFramesLeaveOnlyWithItsOwnMAC() throws {
        let link = FakeLink()
        let relay = try relay(link)
        defer { relay.shutdownAndWait() }
        #expect(relay.startFailure == nil)
        let mine = Self.frame(to: Self.broadcast, from: Self.mac, "mine")
        sendFromGuest(relay, Self.frame(to: Self.broadcast, from: Self.other, "spoofed"))
        sendFromGuest(relay, [0x02, 0x6e])
        sendFromGuest(relay, mine)
        waitFor { !link.written.isEmpty }
        usleep(100_000)
        #expect(link.written == [mine])
    }

    static func ipv4(to destination: [UInt8], from source: [UInt8], _ dst: [UInt8], _ src: [UInt8]) -> [UInt8] {
        var header = [UInt8](repeating: 0, count: 20)
        header[0] = 0x45
        header.replaceSubrange(12..<16, with: src)
        header.replaceSubrange(16..<20, with: dst)
        return destination + source + [0x08, 0x00] + header
    }

    /// Host-only (#24): with `onlyPeer`, IPv4 leaves only for the Mac's side address and reaches
    /// the guest only from it, both ways through the pumps.
    @Test func hostOnlyRelayKeepsTheGuestToTheMacSide() throws {
        let link = FakeLink()
        let relay = try PrivateNetworkRelay(
            network: UUID(), macAddress: "02:6E:69:64:6F:03", onlyPeer: "10.98.3.1",
            options: .init { _, queue in
                link.attach(queue)
                return link
            })
        defer { relay.shutdownAndWait() }
        let (macSide, guest, elsewhere): ([UInt8], [UInt8], [UInt8]) = ([10, 98, 3, 1], [10, 98, 3, 2], [192, 168, 64, 9])
        let toMac = Self.ipv4(to: Self.other, from: Self.mac, macSide, guest)
        sendFromGuest(relay, Self.ipv4(to: Self.other, from: Self.mac, elsewhere, guest))
        sendFromGuest(relay, toMac)
        waitFor { !link.written.isEmpty }
        usleep(100_000)
        #expect(link.written == [toMac])

        let fromMac = Self.ipv4(to: Self.mac, from: Self.other, guest, macSide)
        link.deliver(Self.ipv4(to: Self.mac, from: Self.other, guest, elsewhere))
        link.deliver(fromMac)
        #expect(receivedByGuest(relay) == [fromMac])
    }

    /// The network's frames reach the guest only for its MAC or a group.
    @Test func onlyFramesForTheGuestReachIt() throws {
        let link = FakeLink()
        let relay = try relay(link)
        defer { relay.shutdownAndWait() }
        let unicast = Self.frame(to: Self.mac, from: Self.other, "for-me")
        let group = Self.frame(to: Self.broadcast, from: Self.other, "all")
        link.deliver(Self.frame(to: [0x02, 0x6e, 0x69, 0x64, 0x6f, 0x05], from: Self.other, "not-mine"))
        link.deliver(unicast)
        link.deliver(group)
        #expect(receivedByGuest(relay) == [unicast, group])
    }

    /// vmnet refused: the card leads nowhere, the reason is kept, nothing is ever written.
    @Test func noLinkMeansNoNetwork() throws {
        let relay = try PrivateNetworkRelay(network: UUID(), member: Self.member, options: .init { _, _ in
            throw NidoError.privateNetworkUnavailable("refused")
        })
        defer { relay.shutdownAndWait() }
        #expect(relay.startFailure == "refused")
        sendFromGuest(relay, Self.frame(to: Self.broadcast, from: Self.mac))
        #expect(receivedByGuest(relay, wait: 0.1).isEmpty)
    }

    @Test func shutdownStopsTheLink() throws {
        let link = FakeLink()
        let relay = try relay(link)
        relay.shutdownAndWait()
        #expect(link.stopped)
    }
}
