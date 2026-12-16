/// Keeps one connection per Device: USB, then Pinned Port (`:5555`), then Wireless debugging.
public enum ConnectionChooser {
    public struct Choice: Sendable, Equatable {
        /// The connection to use, if any is online.
        public var keep: AdbConnection?
        /// Network connections to disconnect: every other one, once a connection is kept.
        public var drop: [AdbConnection]
    }

    /// `connections` must all belong to the same Device.
    public static func choose(_ connections: [AdbConnection]) -> Choice {
        let online = connections.filter { $0.state.isOnline }
        // Stable: among equal Routes, the first listed wins; an ip:port beats an mDNS name.
        let ranked = online.enumerated().sorted { a, b in
            if a.element.route != b.element.route { return a.element.route < b.element.route }
            if (a.element.ip != nil) != (b.element.ip != nil) { return a.element.ip != nil }
            return a.offset < b.offset
        }.map(\.element)
        guard let keep = ranked.first else { return Choice(keep: nil, drop: []) }
        let drop = connections.filter { $0.id != keep.id && $0.isNetwork }
        return Choice(keep: keep, drop: drop)
    }

    /// The connection a Device should be shown and used through, online or not.
    public static func best(_ connections: [AdbConnection]) -> AdbConnection? {
        choose(connections).keep ?? connections.min { $0.route < $1.route }
    }
}
