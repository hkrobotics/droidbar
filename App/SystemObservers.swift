import AppKit
import Network

/// Calls back on wake and when the network path changes. No timers.
final class SystemObservers {
    private let onChange: (String) -> Void
    private let monitor = NWPathMonitor()
    private var wakeObserver: (any NSObjectProtocol)?
    private var lastPath: String?

    init(onChange: @escaping (String) -> Void) {
        self.onChange = onChange
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange("wake") }
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let summary = Self.summary(of: path)
            Task { @MainActor in self?.pathChanged(summary) }
        }
        monitor.start(queue: DispatchQueue(label: "droidbar.network"))
    }

    private func pathChanged(_ summary: String) {
        defer { lastPath = summary }
        // The first update describes the network at launch; launch already Auto-connects.
        guard let lastPath, lastPath != summary, summary.hasPrefix("satisfied") else { return }
        onChange("network")
    }

    nonisolated private static func summary(of path: NWPath) -> String {
        let interfaces = path.availableInterfaces.map(\.name).joined(separator: ",")
        return "\(path.status) \(interfaces) \(path.gateways.map { "\($0)" }.joined(separator: ","))"
    }

    deinit {
        monitor.cancel()
    }
}
