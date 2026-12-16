import Foundation

/// One host and port to probe. IPv4 only.
public struct ScanTarget: Hashable, Sendable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }
}

public enum ProbeResult: Sendable, Equatable {
    case open
    /// The host answered and refused: it is up, nothing listens there.
    case closed
    /// The host or network is unreachable.
    case unreachable
    case timedOut
}

/// Probes TCP ports with non-blocking sockets and `poll`, many at once with a short timeout.
/// One Scan of 20,000 ports on a LAN host finishes in a few seconds.
public struct PortScanner: Sendable {
    public var timeout: Duration
    public var concurrency: Int

    public init(timeout: Duration = .milliseconds(400), concurrency: Int = 1024) {
        self.timeout = timeout
        self.concurrency = concurrency
    }

    /// The Wireless debugging port range Scanned on a single IP.
    public static let wirelessDebuggingPorts = 30000...50000

    public func probe(_ target: ScanTarget) async -> ProbeResult {
        await scan([target])[target] ?? .unreachable
    }

    /// Ports in `ports` that accept a connection on `host`, ascending.
    public func openPorts(host: String, ports: ClosedRange<Int>) async -> [Int] {
        let results = await scan(ports.map { ScanTarget(host: host, port: $0) })
        return results.filter { $0.value == .open }.map(\.key.port).sorted()
    }

    /// Probes every target. Runs on its own thread so the blocking `poll` loop never occupies
    /// a Swift concurrency thread.
    public func scan(_ targets: [ScanTarget]) async -> [ScanTarget: ProbeResult] {
        let timeoutMS = Int32(timeout.components.seconds * 1000 + timeout.components.attoseconds / 1_000_000_000_000_000)
        let limit = max(1, min(concurrency, Self.descriptorBudget))
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: Self.scanBlocking(targets, timeoutMS: timeoutMS, limit: limit))
            }
        }
    }

    /// How many sockets may be open at once, after raising the soft descriptor limit.
    static let descriptorBudget: Int = {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return 128 }
        let wanted = min(rlim_t(4096), limit.rlim_max)
        if limit.rlim_cur < wanted {
            limit.rlim_cur = wanted
            _ = setrlimit(RLIMIT_NOFILE, &limit)
            _ = getrlimit(RLIMIT_NOFILE, &limit)
        }
        return max(16, Int(limit.rlim_cur) - 256)
    }()

    private struct Pending {
        var fd: Int32
        var target: ScanTarget
        var deadline: UInt64
    }

    private static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000 }

    static func scanBlocking(_ targets: [ScanTarget], timeoutMS: Int32, limit: Int) -> [ScanTarget: ProbeResult] {
        var results: [ScanTarget: ProbeResult] = [:]
        results.reserveCapacity(targets.count)
        var next = 0
        var pending: [Pending] = []

        while next < targets.count || !pending.isEmpty {
            while pending.count < limit, next < targets.count {
                let target = targets[next]
                next += 1
                switch startConnect(target) {
                case let .immediate(result): results[target] = result
                case let .inProgress(fd): pending.append(Pending(fd: fd, target: target, deadline: now() + UInt64(timeoutMS)))
                }
            }
            guard !pending.isEmpty else { continue }

            var fds = pending.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
            let wait = max(0, Int32(clamping: Int64(pending.map(\.deadline).min()!) - Int64(now())))
            _ = poll(&fds, nfds_t(fds.count), min(wait, 50))
            let current = now()

            var stillPending: [Pending] = []
            stillPending.reserveCapacity(pending.count)
            for (index, item) in pending.enumerated() {
                if fds[index].revents != 0 {
                    results[item.target] = finishConnect(item.fd)
                    close(item.fd)
                } else if current >= item.deadline {
                    results[item.target] = .timedOut
                    close(item.fd)
                } else {
                    stillPending.append(item)
                }
            }
            pending = stillPending
        }
        return results
    }

    private enum Start {
        case immediate(ProbeResult)
        case inProgress(Int32)
    }

    private static func startConnect(_ target: ScanTarget) -> Start {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(clamping: target.port).bigEndian)
        guard inet_pton(AF_INET, target.host, &address.sin_addr) == 1 else { return .immediate(.unreachable) }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return .immediate(.timedOut) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 {
            close(fd)
            return .immediate(.open)
        }
        let code = errno
        if code == EINPROGRESS { return .inProgress(fd) }
        close(fd)
        return .immediate(classify(code))
    }

    private static func finishConnect(_ fd: Int32) -> ProbeResult {
        var code: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &length) == 0 else { return .closed }
        return code == 0 ? .open : classify(code)
    }

    private static func classify(_ code: Int32) -> ProbeResult {
        switch code {
        case ECONNREFUSED, ECONNRESET: .closed
        case EHOSTUNREACH, EHOSTDOWN, ENETUNREACH, ENETDOWN, EADDRNOTAVAIL: .unreachable
        case ETIMEDOUT: .timedOut
        default: .closed
        }
    }
}

/// The Mac's own network, for "Scan Network…".
public enum LocalNetwork {
    /// The Mac's primary IPv4 address: en0 first, then any other active non-loopback interface.
    public static func primaryIPv4() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var found: [(name: String, ip: String)] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard isPrivateIPv4(ip) else { continue }
            found.append((String(cString: entry.ifa_name), ip))
        }
        return (found.first { $0.name == "en0" } ?? found.first)?.ip
    }

    /// Every other host address in `ip`'s /24.
    public static func subnetHosts(around ip: String) -> [String] {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return [] }
        let prefix = parts.prefix(3).joined(separator: ".")
        return (1...254).map { "\(prefix).\($0)" }.filter { $0 != ip }
    }

    public static func isPrivateIPv4(_ ip: String) -> Bool {
        let octets = ip.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (192, 168): return true
        case (172, 16...31): return true
        default: return false
        }
    }
}
