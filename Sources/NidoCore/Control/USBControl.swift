// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation
import Synchronization

/// What `nido usb list|attach|detach` asks the app (#14). Only the app can receive USB devices
/// (AccessoryAccess needs its entitlement), so the CLI hands it the request over a Unix socket.
public struct USBControlRequest: Codable, Sendable, Equatable {
    public enum Operation: String, Codable, Sendable { case list, attach, detach }
    public let op: Operation
    public let vm: String?
    public let device: String?

    public init(op: Operation, vm: String? = nil, device: String? = nil) {
        self.op = op
        self.vm = vm
        self.device = device
    }
}

/// The app's answer: the devices it was given, the VMs that can receive one, or a failure.
public struct USBControlAnswer: Codable, Sendable, Equatable {
    public let devices: [USBDeviceStatus]
    /// The VMs running in the app with a USB controller.
    public let receivers: [String]
    public let failure: USBFailure?

    public init(devices: [USBDeviceStatus] = [], receivers: [String] = [], failure: USBFailure? = nil) {
        self.devices = devices
        self.receivers = receivers
        self.failure = failure
    }
}

/// A USB error as it crosses the socket: the CLI shows it in its own language.
public enum USBFailure: Codable, Sendable, Equatable {
    case needsMacOS27, unavailableInBuild, appNotRunning
    case needsApp(String), notForMac(String), noController(String)
    case deviceNotFound(String), deviceAmbiguous(String), deviceNotAttached(String)
    case deviceInUse(device: String, vm: String)
    case attachFailed(String)

    public init(_ error: NidoError) {
        switch error {
        case .usbNeedsMacOS27: self = .needsMacOS27
        case .usbUnavailableInBuild: self = .unavailableInBuild
        case .usbAppNotRunning: self = .appNotRunning
        case .usbNeedsApp(let vm): self = .needsApp(vm)
        case .usbNotForMac(let vm): self = .notForMac(vm)
        case .usbNoController(let vm): self = .noController(vm)
        case .usbDeviceNotFound(let text): self = .deviceNotFound(text)
        case .usbDeviceAmbiguous(let text): self = .deviceAmbiguous(text)
        case .usbDeviceNotAttached(let device): self = .deviceNotAttached(device)
        case .usbDeviceInUse(let device, let vm): self = .deviceInUse(device: device, vm: vm)
        case .usbAttachFailed(let reason): self = .attachFailed(reason)
        default: self = .attachFailed(error.localizedDescription)
        }
    }

    public var error: NidoError {
        switch self {
        case .needsMacOS27: .usbNeedsMacOS27
        case .unavailableInBuild: .usbUnavailableInBuild
        case .appNotRunning: .usbAppNotRunning
        case .needsApp(let vm): .usbNeedsApp(vm)
        case .notForMac(let vm): .usbNotForMac(vm)
        case .noController(let vm): .usbNoController(vm)
        case .deviceNotFound(let text): .usbDeviceNotFound(text)
        case .deviceAmbiguous(let text): .usbDeviceAmbiguous(text)
        case .deviceNotAttached(let device): .usbDeviceNotAttached(device)
        case .deviceInUse(let device, let vm): .usbDeviceInUse(device: device, vm: vm)
        case .attachFailed(let reason): .usbAttachFailed(reason)
        }
    }
}

/// The app's end of `nido usb`: `<user temp dir>/nido-agent/usb.sock`, in the same private
/// directory as the agent sockets (`AgentControlServer.prepareDirectory`: 0700, this user's), the
/// socket itself 0600, and only peers of the same user (`getpeereid`). One request line in, one
/// answer line out, then the connection closes. Requests are handled one at a time.
///
/// Whoever can write to it can attach a device macOS already gave to Nido to a VM running in
/// the app: the same power as the user at the app's menu, no more.
public final class USBControlServer: Sendable {
    public typealias Handler = @MainActor @Sendable (USBControlRequest) async -> USBControlAnswer

    static let maxLineBytes = 4096
    static let ioTimeoutSeconds = 5

    public static func socketURL(root: URL = AgentControlServer.defaultRoot) -> URL {
        root.appendingPathComponent("usb.sock")
    }

    private let listenFD: Int32
    private let wakeRead: Int32
    private let wakeWrite: Int32
    private let socketURL: URL
    private let socketDevice: dev_t
    private let socketInode: ino_t
    private let stopped = Mutex(false)
    private let ended = DispatchSemaphore(value: 0)

    private init(listenFD: Int32, wake: (Int32, Int32), socketURL: URL, socketID: (dev_t, ino_t)) {
        self.listenFD = listenFD
        self.wakeRead = wake.0
        self.wakeWrite = wake.1
        self.socketURL = socketURL
        self.socketDevice = socketID.0
        self.socketInode = socketID.1
    }

    /// Binds the socket and serves it on a thread of its own until `stop()`. A socket another
    /// live owner serves (a second copy of the app) is left alone: `.agentSocketInUse`.
    public static func start(root: URL = AgentControlServer.defaultRoot, handler: @escaping Handler) throws
        -> USBControlServer
    {
        try AgentControlServer.prepareDirectory(root)
        let lock = try AgentControlServer.lockDirectory(root)
        defer { _ = Darwin.close(lock) }
        let url = socketURL(root: root)
        try AgentControlServer.claim(url)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AgentControlServer.posixError() }
        var keep = false
        defer { if !keep { _ = Darwin.close(fd) } }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var address = try AgentControlServer.socketAddress(url)
        let previous = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previous)
        guard bound == 0 else { throw AgentControlServer.posixError() }
        var info = stat()
        guard listen(fd, 8) == 0, lstat(url.path, &info) == 0 else {
            let error = AgentControlServer.posixError()
            _ = Darwin.unlink(url.path)
            throw error
        }
        var pipeFDs: [Int32] = [0, 0]
        guard pipe(&pipeFDs) == 0 else {
            let error = AgentControlServer.posixError()
            _ = Darwin.unlink(url.path)
            throw error
        }
        keep = true
        let server = USBControlServer(
            listenFD: fd, wake: (pipeFDs[0], pipeFDs[1]), socketURL: url, socketID: (info.st_dev, info.st_ino))
        Thread { server.acceptLoop(handler) }.start()
        return server
    }

    /// Stops serving and removes the socket (only if it is still this server's).
    public func stop() {
        let first = stopped.withLock { done -> Bool in
            defer { done = true }
            return !done
        }
        guard first else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWrite, &byte, 1)
        ended.wait()
        var info = stat()
        if lstat(socketURL.path, &info) == 0, info.st_dev == socketDevice, info.st_ino == socketInode {
            _ = Darwin.unlink(socketURL.path)
        }
        _ = Darwin.close(listenFD)
        _ = Darwin.close(wakeRead)
        _ = Darwin.close(wakeWrite)
    }

    private func acceptLoop(_ handler: @escaping Handler) {
        defer { ended.signal() }
        var fds = [pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
                   pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0)]
        while true {
            let ready = poll(&fds, 2, -1)
            if ready < 0 {
                if errno == EINTR { continue }
                return
            }
            if fds[1].revents != 0 { return }
            guard fds[0].revents & Int16(POLLIN) != 0 else {
                if fds[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { return }
                continue
            }
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else {
                if errno == EMFILE || errno == ENFILE { usleep(100_000) }
                continue
            }
            serve(fd, handler)
            _ = Darwin.close(fd)
        }
    }

    /// One request: a peer of another user, or a line that isn't a request, gets no answer.
    private func serve(_ fd: Int32, _ handler: @escaping Handler) {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(), USBSocketIO.configure(fd) else { return }
        guard let line = USBSocketIO.readLine(fd, limit: Self.maxLineBytes),
              let request = try? JSONDecoder().decode(USBControlRequest.self, from: line)
        else { return }
        let done = DispatchSemaphore(value: 0)
        let answer = Mutex(USBControlAnswer(failure: .appNotRunning))
        Task { @MainActor in
            let result = await handler(request)
            answer.withLock { $0 = result }
            done.signal()
        }
        done.wait()
        guard let data = try? JSONEncoder().encode(answer.withLock { $0 }) else { return }
        USBSocketIO.write(data + Data([0x0a]), to: fd)
    }
}

/// `nido usb`'s end: one request, one answer.
public struct USBControlClient: Sendable {
    public let socketURL: URL
    /// An attach may wait for the guest's USB stack: generous, but bounded.
    public var timeoutSeconds = 30

    public init(socketURL: URL = USBControlServer.socketURL()) {
        self.socketURL = socketURL
    }

    /// The app's answer; `.usbAppNotRunning` when no app serves the socket.
    public func send(_ request: USBControlRequest) throws(NidoError) -> USBControlAnswer {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .usbAppNotRunning }
        defer { _ = Darwin.close(fd) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        guard var address = try? AgentControlServer.socketAddress(socketURL) else { throw .usbAppNotRunning }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0, USBSocketIO.configure(fd, timeoutSeconds: timeoutSeconds),
              let body = try? JSONEncoder().encode(request), USBSocketIO.write(body + Data([0x0a]), to: fd),
              let line = USBSocketIO.readLine(fd, limit: 1 << 20),
              let answer = try? JSONDecoder().decode(USBControlAnswer.self, from: line)
        else { throw .usbAppNotRunning }
        return answer
    }
}

enum USBSocketIO {
    /// Blocking, no SIGPIPE, bounded waits both ways.
    static func configure(_ fd: Int32, timeoutSeconds: Int = USBControlServer.ioTimeoutSeconds) -> Bool {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) == 0 else { return false }
        var one: Int32 = 1
        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
            && setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
            && setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
    }

    /// Bytes up to the first newline (excluded); nil on EOF, error, timeout or a longer line.
    static func readLine(_ fd: Int32, limit: Int) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count <= limit {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            if let end = buffer[..<count].firstIndex(of: 0x0a) {
                data.append(contentsOf: buffer[..<end])
                return data.count <= limit ? data : nil
            }
            data.append(contentsOf: buffer[..<count])
        }
        return nil
    }

    @discardableResult
    static func write(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }
}
