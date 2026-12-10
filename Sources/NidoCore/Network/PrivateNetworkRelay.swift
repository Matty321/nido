// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation
import Synchronization
import vmnet

/// The Mac side of a VM's second network card on Nido's private network (#12): a vmnet
/// host-mode interface in production, a fake in tests.
protocol PrivateLink: AnyObject {
    /// Largest frame read or written.
    var maxPacketSize: Int { get }
    /// `handler` runs on the relay's queue whenever frames may be waiting.
    func onPacketsAvailable(_ handler: @escaping () -> Void)
    /// Fills up to `buffers.count` buffers with waiting frames and returns their lengths; empty
    /// when nothing waits.
    func read(into buffers: [UnsafeMutableRawBufferPointer]) -> [Int]
    func write(_ frames: [UnsafeRawBufferPointer])
    func stop()
}

/// Joins a VM's second network card (`VZFileHandleNetworkDeviceAttachment` on `guestHandle`, a
/// unixgram socketpair) to Nido's private network: a vmnet interface in host mode with the
/// network's identifier (`PrivateNetwork.identifier`). vmnet puts every interface with that
/// identifier, in whichever process, on one isolated network of its own: no DHCP, no gateway, no
/// address of the Mac on it (none is asked for), nothing else of the Mac's or the LAN's.
///
/// The relay only passes frames, with two checks: a frame from the guest leaves only with the
/// card's own MAC as its source, and a frame reaches the guest only when it is for that MAC or
/// for a group (broadcast, multicast). When vmnet does not start, `startFailure` says why and the
/// card leads nowhere: the VM starts without the private network, never with anything else.
public final class PrivateNetworkRelay: @unchecked Sendable {
    /// How the relay starts its link; tests replace vmnet.
    public struct Options: Sendable {
        var startLink: @Sendable (UUID, DispatchQueue) throws -> any PrivateLink

        public init() {
            startLink = { try VmnetHostLink.start(network: $0, queue: $1) }
        }

        /// A host-only network (#24): the same isolated host-mode interface, with `link`'s Mac
        /// side address set on the Mac's end, so the Mac reaches the VM on it.
        public static func hostOnly(_ link: HostOnlyLink) -> Options {
            let address = link.macSideAddress
            return Options { try VmnetHostLink.start(network: $0, queue: $1, macSide: (address, HostOnlyNetwork.subnetMask)) }
        }

        init(startLink: @escaping @Sendable (UUID, DispatchQueue) throws -> any PrivateLink) {
            self.startLink = startLink
        }
    }

    /// The guest's end of the socketpair, for `VZFileHandleNetworkDeviceAttachment`.
    public let guestHandle: FileHandle
    /// Why the private network did not start (the card then leads nowhere); nil when it runs.
    public let startFailure: String?

    static let batchSize = 32
    private let hostFD: Int32
    private let mac: [UInt8]
    /// The Mac side's IPv4 address on a host-only network (#24); nil on the private network.
    private let peer: [UInt8]?
    private let link: (any PrivateLink)?
    private let queue = DispatchQueue(label: "nido.private-network", qos: .userInitiated)
    private var readSource: DispatchSourceRead?
    private var isStopped = false
    private let guestBuffers: [UnsafeMutableRawBufferPointer]
    private let linkBuffers: [UnsafeMutableRawBufferPointer]

    /// Throws only when the relay itself cannot exist (an invalid MAC, no socketpair); a vmnet
    /// failure is `startFailure`.
    public convenience init(network: UUID, member: PrivateNetworkMember, options: Options = Options()) throws {
        try self.init(network: network, macAddress: member.macAddress, options: options)
    }

    /// The same relay for any card MAC. `onlyPeer` (the host-only network, #24): the dotted IPv4
    /// address of the Mac's side; frames then pass only as `hostOnlyAllows` says, whatever the
    /// Mac's routing would do with them.
    public init(network: UUID, macAddress: String, onlyPeer: String? = nil, options: Options = Options()) throws {
        if let onlyPeer {
            guard let peer = Self.ipv4Octets(onlyPeer) else {
                throw NidoError.invalidResources("host-only address")
            }
            self.peer = peer
        } else {
            peer = nil
        }
        guard let mac = Self.octets(macAddress) else {
            throw NidoError.invalidResources(L10n.string("invalid MAC address"))
        }
        var fds: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &fds) == 0 else {
            throw NidoError.invalidResources("socketpair: \(String(cString: strerror(errno)))")
        }
        // Apple's guidance for VZFileHandleNetworkDeviceAttachment: receive buffer >= 2x send.
        for fd in fds {
            var send: Int32 = 1 << 20
            var receive: Int32 = 4 << 20
            var noSignal: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &send, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &receive, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        }
        _ = fcntl(fds[1], F_SETFL, fcntl(fds[1], F_GETFL) | O_NONBLOCK)
        _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        guestHandle = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        hostFD = fds[1]
        self.mac = mac

        var link: (any PrivateLink)?
        var failure: String?
        do {
            link = try options.startLink(network, queue)
        } catch {
            if case NidoError.privateNetworkUnavailable(let reason) = error {
                failure = reason
            } else {
                failure = error.localizedDescription
            }
        }
        self.link = link
        startFailure = failure
        let packetSize = max(link?.maxPacketSize ?? 1514, 1514)
        // One spare byte: a datagram longer than a frame shows up as `packetSize + 1` and is dropped.
        guestBuffers = Self.allocate(Self.batchSize, size: packetSize + 1)
        linkBuffers = link == nil ? [] : Self.allocate(Self.batchSize, size: packetSize)
        queue.sync { startPumps() }
    }

    deinit {
        teardown()
        for buffer in guestBuffers + linkBuffers { buffer.deallocate() }
    }

    /// Stops the link; the guest's end then leads nowhere. Never waits. Idempotent.
    public func shutdown() {
        queue.async { self.teardown() }
    }

    /// As `shutdown`, but returns once the link is stopped. Blocks: never on the main actor.
    public func shutdownAndWait() {
        queue.sync { teardown() }
    }

    // MARK: - Frames

    /// A frame from the guest may leave: a whole Ethernet header whose source is the card's MAC.
    static func fromGuest(_ frame: UnsafeRawBufferPointer, mac: [UInt8]) -> Bool {
        frame.count >= 14 && (0..<6).allSatisfy { frame[6 + $0] == mac[$0] }
    }

    /// A frame may reach the guest: for the card's MAC, or for a group (broadcast, multicast).
    static func toGuest(_ frame: UnsafeRawBufferPointer, mac: [UInt8]) -> Bool {
        guard frame.count >= 14 else { return false }
        return frame[0] & 0x01 != 0 || (0..<6).allSatisfy { frame[$0] == mac[$0] }
    }

    /// Host-only (#24): the Mac forwards IP between its interfaces whenever Apple's NAT runs, so
    /// the relay keeps the guest to the Mac's side address itself. Out of the guest: ARP, or IPv4
    /// to `peer`. Into the guest: ARP, or IPv4 from `peer`. Nothing else (no IPv6, no other
    /// address of the Mac, no network the Mac would route to).
    static func hostOnlyAllows(_ frame: UnsafeRawBufferPointer, peer: [UInt8], outbound: Bool) -> Bool {
        guard frame.count >= 14 else { return false }
        switch (frame[12], frame[13]) {
        case (0x08, 0x06):
            return true
        case (0x08, 0x00):
            guard frame.count >= 34, frame[14] >> 4 == 4 else { return false }
            let start = outbound ? 30 : 26
            return (0..<4).allSatisfy { frame[start + $0] == peer[$0] }
        default:
            return false
        }
    }

    static func ipv4Octets(_ address: String) -> [UInt8]? {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        return parts.count == 4 && octets.count == 4 ? octets : nil
    }

    static func octets(_ mac: String) -> [UInt8]? {
        guard let normalized = PrivateNetwork.normalizedMAC(mac) else { return nil }
        return normalized.split(separator: ":").compactMap { UInt8($0, radix: 16) }
    }

    // MARK: - Pumps

    private static func allocate(_ count: Int, size: Int) -> [UnsafeMutableRawBufferPointer] {
        (0..<count).map { _ in UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16) }
    }

    private func startPumps() {
        let read = DispatchSource.makeReadSource(fileDescriptor: hostFD, queue: queue)
        read.setEventHandler { [weak self] in self?.drainGuest() }
        let fd = hostFD
        read.setCancelHandler { close(fd) }
        read.resume()
        readSource = read
        link?.onPacketsAvailable { [weak self] in self?.drainLink() }
    }

    /// Guest → network. Without a link every frame is read and dropped.
    private func drainGuest() {
        guard !isStopped else { return }
        for _ in 0..<4 {
            var lengths: [Int] = []
            while lengths.count < guestBuffers.count {
                let buffer = guestBuffers[lengths.count]
                let count = recv(hostFD, buffer.baseAddress, buffer.count, MSG_DONTWAIT)
                guard count > 0 else { break }
                lengths.append(count)
            }
            if lengths.isEmpty { return }
            if let link {
                var forward: [UnsafeRawBufferPointer] = []
                for (index, length) in lengths.enumerated() where length <= link.maxPacketSize {
                    let frame = UnsafeRawBufferPointer(rebasing: guestBuffers[index][0..<length])
                    if Self.fromGuest(frame, mac: mac),
                        peer.map({ Self.hostOnlyAllows(frame, peer: $0, outbound: true) }) ?? true {
                        forward.append(frame)
                    }
                }
                if !forward.isEmpty { link.write(forward) }
            }
            if lengths.count < guestBuffers.count { return }
        }
        queue.async { [weak self] in self?.drainGuest() }
    }

    /// Network → guest.
    private func drainLink() {
        guard !isStopped, let link else { return }
        for _ in 0..<4 {
            let lengths = link.read(into: linkBuffers)
            if lengths.isEmpty { return }
            for (index, length) in lengths.enumerated() where length > 0 && length <= linkBuffers[index].count {
                let frame = UnsafeRawBufferPointer(rebasing: linkBuffers[index][0..<length])
                if Self.toGuest(frame, mac: mac),
                    peer.map({ Self.hostOnlyAllows(frame, peer: $0, outbound: false) }) ?? true {
                    _ = send(hostFD, frame.baseAddress, length, MSG_DONTWAIT)
                }
            }
            if lengths.count < linkBuffers.count { return }
        }
        // vmnet signals new packets only once: continue after what is queued meanwhile.
        queue.async { [weak self] in self?.drainLink() }
    }

    private func teardown() {
        guard !isStopped else { return }
        isStopped = true
        readSource?.cancel()
        readSource = nil
        link?.stop()
    }
}

/// A vmnet host-mode interface on the isolated network `network` (`vmnet_network_identifier_key`):
/// it reaches only the other interfaces with that identifier. vmnet gives such a network no DHCP,
/// and Nido asks no address of the Mac on it.
final class VmnetHostLink: PrivateLink {
    let maxPacketSize: Int
    private let interface: interface_ref
    private let queue: DispatchQueue
    private let descriptors: UnsafeMutablePointer<vmpktdesc>
    private let vectors: UnsafeMutablePointer<iovec>
    private let capacity = PrivateNetworkRelay.batchSize

    /// Most time `vmnet_start_interface` may take.
    static let startTimeout: DispatchTimeInterval = .seconds(10)

    private init(interface: interface_ref, queue: DispatchQueue, maxPacketSize: Int) {
        self.interface = interface
        self.queue = queue
        self.maxPacketSize = maxPacketSize
        descriptors = .allocate(capacity: capacity)
        vectors = .allocate(capacity: capacity)
    }

    deinit {
        descriptors.deallocate()
        vectors.deallocate()
    }

    /// Starts the interface with its callbacks on `queue`; throws
    /// `NidoError.privateNetworkUnavailable` when vmnet refuses or times out.
    /// `macSide`: an IPv4 address and mask for the Mac's end of the network (host-only, #24);
    /// nil for the private network, where the Mac has no address.
    static func start(
        network: UUID, queue: DispatchQueue, macSide: (address: String, mask: String)? = nil
    ) throws -> any PrivateLink {
        let description = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(
            description, vmnet_operation_mode_key, UInt64(operating_modes_t.VMNET_HOST_MODE.rawValue))
        withUnsafeBytes(of: network.uuid) { raw in
            xpc_dictionary_set_uuid(description, vmnet_network_identifier_key, raw.bindMemory(to: UInt8.self).baseAddress!)
        }
        if let macSide {
            xpc_dictionary_set_string(description, vmnet_host_ip_address_key, macSide.address)
            xpc_dictionary_set_string(description, vmnet_host_subnet_mask_key, macSide.mask)
        }
        struct Started: Sendable {
            var status: vmnet_return_t = .VMNET_FAILURE
            var maxPacketSize = 0
        }
        final class Box: Sendable { let value = Mutex(Started()) }
        let result = Box()
        let done = DispatchSemaphore(value: 0)
        let started = vmnet_start_interface(description, queue) { status, parameters in
            var value = Started(status: status)
            if let parameters {
                value.maxPacketSize = Int(xpc_dictionary_get_uint64(parameters, vmnet_max_packet_size_key))
            }
            result.value.withLock { $0 = value }
            done.signal()
        }
        guard let interface = started else {
            throw NidoError.privateNetworkUnavailable(L10n.string("vmnet didn’t create the interface"))
        }
        guard done.wait(timeout: .now() + startTimeout) == .success else {
            vmnet_stop_interface(interface, queue) { _ in }
            throw NidoError.privateNetworkUnavailable(L10n.string("vmnet didn’t answer in time"))
        }
        let value = result.value.withLock { $0 }
        guard value.status == .VMNET_SUCCESS else {
            throw NidoError.privateNetworkUnavailable(
                L10n.string("vmnet refused the interface (code \(String(value.status.rawValue)))"))
        }
        return VmnetHostLink(interface: interface, queue: queue, maxPacketSize: max(value.maxPacketSize, 1514))
    }

    func onPacketsAvailable(_ handler: @escaping () -> Void) {
        nonisolated(unsafe) let handler = handler
        vmnet_interface_set_event_callback(interface, .VMNET_INTERFACE_PACKETS_AVAILABLE, queue) { _, _ in
            handler()
        }
    }

    func read(into buffers: [UnsafeMutableRawBufferPointer]) -> [Int] {
        let count = min(buffers.count, capacity)
        for index in 0..<count {
            vectors[index] = iovec(iov_base: buffers[index].baseAddress, iov_len: buffers[index].count)
            descriptors[index] = vmpktdesc(
                vm_pkt_size: buffers[index].count, vm_pkt_iov: vectors + index, vm_pkt_iovcnt: 1, vm_flags: 0)
        }
        var received = Int32(count)
        guard vmnet_read(interface, descriptors, &received) == .VMNET_SUCCESS, received > 0 else { return [] }
        return (0..<Int(received)).map { descriptors[$0].vm_pkt_size }
    }

    func write(_ frames: [UnsafeRawBufferPointer]) {
        var start = 0
        while start < frames.count {
            let count = min(frames.count - start, capacity)
            for index in 0..<count {
                let frame = frames[start + index]
                vectors[index] = iovec(iov_base: UnsafeMutableRawPointer(mutating: frame.baseAddress), iov_len: frame.count)
                descriptors[index] = vmpktdesc(
                    vm_pkt_size: frame.count, vm_pkt_iov: vectors + index, vm_pkt_iovcnt: 1, vm_flags: 0)
            }
            var written = Int32(count)
            _ = vmnet_write(interface, descriptors, &written)
            start += count
        }
    }

    func stop() {
        vmnet_interface_set_event_callback(interface, .VMNET_INTERFACE_PACKETS_AVAILABLE, nil, nil)
        vmnet_stop_interface(interface, queue) { _ in }
    }
}
