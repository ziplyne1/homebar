// Raw-socket WebSocket client for Home Assistant's websocket API.
//
// Ported from hacli's `__watch` daemon almost verbatim. That daemon originally
// used URLSessionWebSocketTask and hung forever under launchd (Local Network
// privacy gating didn't apply correctly to a bare unbundled executable's
// Network.framework connections, while curl/plain BSD sockets connected fine
// from the same context). Raw POSIX sockets sidestepped it. Keeping the same
// approach here even though this runs inside a real signed app bundle, since
// it's proven to work and URLSession buys nothing extra for a text-frame-only
// client.
import Darwin
import Foundation

public struct HAConfig: Sendable {
    public let baseURL: String
    public let token: String

    public init(baseURL: String, token: String) {
        self.baseURL = baseURL
        self.token = token
    }
}

public enum HAConnectionState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected
}

struct WSError: Error { let message: String }

public final class HAWebSocketClient: @unchecked Sendable {
    private let config: HAConfig
    private let entities: [String]

    /// Called on a private background queue - hop to @MainActor yourself if updating UI.
    public var onStateChange: (@Sendable (HAConnectionState) -> Void)?
    /// Called on a private background queue with a raw HA state object (`{"state": ..., "attributes": {...}}`) for `entityID`.
    public var onEntityUpdate: (@Sendable (_ entityID: String, _ state: [String: Any]) -> Void)?
    public var onLog: (@Sendable (String) -> Void)?

    private var thread: Thread?
    private let stopFlag = NSLock()
    private var stopped = false
    private var activeFD: Int32 = -1

    public init(config: HAConfig, entities: [String]) {
        self.config = config
        self.entities = entities
    }

    public func start() {
        guard thread == nil else { return }
        stopped = false
        let t = Thread { [weak self] in self?.run() }
        t.name = "HomeBarKit.HAWebSocketClient"
        t.stackSize = 512 * 1024
        thread = t
        t.start()
    }

    /// Sets the stop flag *and* closes the live socket (if any) so a blocked
    /// `read()` wakes up immediately instead of sitting on its ~25s timeout
    /// before the background thread notices it should exit. Without this, a
    /// stale connection from a previous `start()` can linger long enough to
    /// report `.disconnected` well after a newer connection has already
    /// reported `.connected` - see HomeBarCore's generation guard for the
    /// other half of this fix.
    public func stop() {
        stopFlag.lock()
        stopped = true
        let fd = activeFD
        stopFlag.unlock()
        if fd >= 0 { close(fd) }
    }

    private func isStopped() -> Bool {
        stopFlag.lock()
        defer { stopFlag.unlock() }
        return stopped
    }

    private func log(_ s: String) { onLog?(s) }

    private func run() {
        signal(SIGPIPE, SIG_IGN)

        guard let base = URL(string: config.baseURL), let host = base.host else {
            log("invalid base_url: \(config.baseURL)")
            return
        }
        guard base.scheme != "https" else {
            log("wss (TLS) isn't supported yet")
            return
        }
        let port = UInt16(base.port ?? 80)
        let path = base.path + "/api/websocket"

        var reconnectDelay: Double = 2
        while !isStopped() {
            runConnection(host: host, port: port, path: path)
            if isStopped() { break }
            log("disconnected, retrying in \(Int(reconnectDelay))s")
            Thread.sleep(forTimeInterval: reconnectDelay)
            reconnectDelay = min(reconnectDelay * 2, 60)
        }
        onStateChange?(.disconnected)
    }

    private func runConnection(host: String, port: UInt16, path: String) {
        onStateChange?(.connecting)
        log("connecting to \(host):\(port)\(path)")
        var fd: Int32 = -1
        do {
            fd = try posixConnect(host: host, port: port)
            try wsHandshake(fd: fd, host: host, path: path)
        } catch {
            log("connect failed: \(error)")
            if fd >= 0 { close(fd) }
            return
        }
        stopFlag.lock(); activeFD = fd; stopFlag.unlock()
        defer {
            close(fd)
            stopFlag.lock()
            if activeFD == fd { activeFD = -1 }
            stopFlag.unlock()
        }

        var msgId = 1
        var lastPing = Date().timeIntervalSince1970

        func send(_ obj: [String: Any]) throws {
            guard let data = try? JSONSerialization.data(withJSONObject: obj), let str = String(data: data, encoding: .utf8) else { return }
            try wsSendText(fd: fd, str)
        }

        while !isStopped() {
            let text: String?
            do {
                text = try wsReadMessage(fd: fd)
            } catch let e as WSError where e.message == "read timeout" {
                let now = Date().timeIntervalSince1970
                if now - lastPing > 20 {
                    lastPing = now
                    do { try send(["id": 999_999, "type": "ping"]) } catch { log("ping failed: \(error)"); return }
                }
                continue
            } catch {
                log("connection error: \(error)")
                return
            }
            guard let text = text, let data = text.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                log("connection closed by server")
                return
            }

            switch obj["type"] as? String {
            case "auth_required":
                do { try send(["type": "auth", "access_token": config.token]) } catch { log("auth send failed: \(error)"); return }
            case "auth_invalid":
                log("HA rejected the access token")
                return
            case "auth_ok":
                log("authenticated, subscribing to \(entities.count) entities")
                onStateChange?(.connected)
                do {
                    if !entities.isEmpty {
                        try send(["id": msgId, "type": "subscribe_trigger", "trigger": ["platform": "state", "entity_id": entities]])
                    }
                } catch { log("subscribe failed: \(error)"); return }
                msgId += 1
                lastPing = Date().timeIntervalSince1970
            case "event":
                if let event = obj["event"] as? [String: Any],
                   let variables = event["variables"] as? [String: Any],
                   let trigger = variables["trigger"] as? [String: Any],
                   let entityId = trigger["entity_id"] as? String,
                   let toState = trigger["to_state"] as? [String: Any] {
                    onEntityUpdate?(entityId, toState)
                }
            default:
                break
            }
        }
    }
}

// MARK: - Raw POSIX socket + WebSocket framing

func posixConnect(host: String, port: UInt16) throws -> Int32 {
    var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM,
                          ai_protocol: IPPROTO_TCP, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
    var res: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else {
        throw WSError(message: "DNS lookup failed for \(host)")
    }
    defer { freeaddrinfo(res) }

    var lastErrno: Int32 = 0
    var p: UnsafeMutablePointer<addrinfo>? = first
    while let addr = p {
        let fd = socket(addr.pointee.ai_family, addr.pointee.ai_socktype, addr.pointee.ai_protocol)
        if fd >= 0 {
            if connect(fd, addr.pointee.ai_addr, addr.pointee.ai_addrlen) == 0 {
                var timeout = timeval(tv_sec: 25, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                return fd
            }
            lastErrno = errno
            close(fd)
        } else {
            lastErrno = errno
        }
        p = addr.pointee.ai_next
    }
    throw WSError(message: "could not connect to \(host):\(port) (errno \(lastErrno): \(String(cString: strerror(lastErrno)))")
}

func readExact(_ fd: Int32, _ count: Int) throws -> [UInt8] {
    guard count > 0 else { return [] }
    var buf = [UInt8](repeating: 0, count: count)
    var total = 0
    var timedOut = false
    buf.withUnsafeMutableBufferPointer { ptr in
        while total < count {
            let n = read(fd, ptr.baseAddress!.advanced(by: total), count - total)
            if n > 0 { total += n; continue }
            if n < 0, (errno == EAGAIN || errno == EWOULDBLOCK) { timedOut = true }
            break
        }
    }
    if timedOut { throw WSError(message: "read timeout") }
    guard total == count else { throw WSError(message: "connection closed") }
    return buf
}

func wsHandshake(fd: Int32, host: String, path: String) throws {
    let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
    let req = "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n"
    let reqBytes = Array(req.utf8)
    let sent = reqBytes.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
    guard sent == reqBytes.count else { throw WSError(message: "failed writing handshake") }

    var header: [UInt8] = []
    while header.count < 4 || header.suffix(4) != [13, 10, 13, 10] {
        header += try readExact(fd, 1)
        if header.count > 8192 { throw WSError(message: "handshake response too large") }
    }
    let status = String(bytes: header, encoding: .utf8) ?? ""
    guard status.contains(" 101 ") else { throw WSError(message: "handshake rejected: \(status.split(separator: "\r").first ?? "")") }
}

func wsSendText(fd: Int32, _ text: String) throws {
    var payload = Array(text.utf8)
    var frame: [UInt8] = [0x81]
    let len = payload.count
    if len < 126 {
        frame.append(0x80 | UInt8(len))
    } else if len < 65536 {
        frame.append(0x80 | 126)
        frame.append(UInt8((len >> 8) & 0xff))
        frame.append(UInt8(len & 0xff))
    } else {
        frame.append(0x80 | 127)
        for shift in stride(from: 56, through: 0, by: -8) { frame.append(UInt8((len >> shift) & 0xff)) }
    }
    let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
    frame += mask
    for i in 0..<payload.count { payload[i] ^= mask[i % 4] }
    frame += payload
    let sent = frame.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
    guard sent == frame.count else { throw WSError(message: "failed writing frame") }
}

func wsReadMessage(fd: Int32) throws -> String? {
    var payload: [UInt8] = []
    while true {
        let header = try readExact(fd, 2)
        let opcode = header[0] & 0x0f
        let fin = (header[0] & 0x80) != 0
        var len = Int(header[1] & 0x7f)
        if len == 126 {
            let ext = try readExact(fd, 2)
            len = Int(ext[0]) << 8 | Int(ext[1])
        } else if len == 127 {
            let ext = try readExact(fd, 8)
            len = ext.reduce(0) { ($0 << 8) | Int($1) }
        }
        let framePayload = try readExact(fd, len)

        switch opcode {
        case 0x8:
            return nil
        case 0x9:
            var pong: [UInt8] = [0x8A, 0x80]
            let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
            pong += mask
            var body = framePayload
            for i in 0..<body.count { body[i] ^= mask[i % 4] }
            pong[1] = 0x80 | UInt8(body.count)
            pong += body
            _ = pong.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
            continue
        case 0xA:
            continue
        default:
            payload += framePayload
            if fin { return String(bytes: payload, encoding: .utf8) }
        }
    }
}
