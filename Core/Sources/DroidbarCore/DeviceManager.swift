import Foundation
import os

/// Owns the device state: config, adb connections, identification, Scans and Mirroring.
/// The app talks to it with async calls and receives a new `Snapshot` whenever the menu
/// would look different.
public actor DeviceManager {
    public struct Environment: Sendable {
        public var runner: any CommandRunning
        public var scanner: PortScanner
        public var resolver: ToolResolver
        /// Where scrcpy output is appended, one file per Device. Nil discards it.
        public var logDirectory: URL?
        /// False for `--dump-state`: look, but never connect, disconnect or change settings.
        public var allowsChanges: Bool
        /// The starting height of a Mirroring window, in pixels.
        public var mirrorWindowHeight: @Sendable () -> Int? = { MirrorWindow.defaultHeight() }
        /// The starting size of an App Window's virtual screen and window, in pixels.
        public var appWindowSize: @Sendable (_ shape: AppWindow.Size) -> AppWindow.Size? = { AppWindow.defaultSize(shape: $0) }
        /// The icon helper (`droidbar-icons.dex`) and where icons are kept. Nil: no app icons.
        public var iconHelper: URL?
        public var iconCache: AppIconCache?
        /// Starts the long-running `logcat` stream Notification Mirroring reads (a fake in tests).
        public var lineStream: @Sendable (URL, [String]) throws -> LineStream = { try LineStream($0, arguments: $1) }

        public init(runner: any CommandRunning = ProcessRunner(), scanner: PortScanner = PortScanner(),
                    resolver: ToolResolver = ToolResolver(), logDirectory: URL? = nil, allowsChanges: Bool = true) {
            self.runner = runner
            self.scanner = scanner
            self.resolver = resolver
            self.logDirectory = logDirectory
            self.allowsChanges = allowsChanges
        }
    }

    struct MirrorSession: Equatable {
        var pid: Int32
        var adbSerial: String?
        /// The Profile it was started with; nil for a session found running.
        var profile: String?
        /// The file a recording session writes.
        var recordingPath: String?
        var startedAt: ContinuousClock.Instant = .now
        /// Which automatic restart started it (0: the user did).
        var restartAttempt = 0
        /// Stop Mirroring was chosen: its exit never restarts it.
        var stopRequested = false
        /// Where scrcpy's output goes, and how long that file was when this session started, so its
        /// own part can be read for a failure reason.
        var logFile: URL?
        var logOffset: UInt64 = 0
        /// No window (Listen): scrcpy then never notices SIGTERM, so Stop ends it with SIGKILL.
        var windowless = false
        /// It plays the Device's sound on the Mac. Unknown (false) for a session found running.
        var audio = false
        var wantsAudio = false
    }

    let env: Environment
    let configManager: ConfigManager
    let exitWatcher = ProcessExitWatcher()
    let log = Logger(subsystem: "com.hkumar.droidbar", category: "devices")

    var tools = ResolvedTools()
    /// Physical Devices' connections. Emulators are kept apart in `emulatorConnections`.
    var connections: [AdbConnection] = []
    /// Identification results by adb transport name.
    private var properties: [String: DeviceProperties] = [:]
    var sessions: [AndroidTarget: MirrorSession] = [:]
    /// Restarts waiting for their delay, by the attempt number they will make.
    var pendingRestarts: [AndroidTarget: Int] = [:]
    let restartPolicy: MirrorRestartPolicy
    var eventHandler: (@Sendable (ManagerEvent) -> Void)?
    private var connecting: Set<DeviceID> = []
    var notPaired: Set<DeviceID> = []
    /// Devices the user disconnected: not Auto-connected again until wake or network change.
    private var userDisconnected: Set<DeviceID> = []
    /// IPs whose Scan found nothing recently, so opening the menu does not Scan them again.
    var batteries: [DeviceID: Battery] = [:]
    var recentScanMisses: [String: ContinuousClock.Instant] = [:]
    private var activity: String?
    var message: String?
    private var autoConnectRunning = false
    private var autoConnectRequested = false

    private var observer: (@Sendable (Snapshot) -> Void)?
    private var lastPublished: Snapshot?

    // Virtual Devices (stage 2)
    /// adb's `emulator-NNNN` connections.
    var emulatorConnections: [AdbConnection] = []
    /// AVD names of running emulators, by `emulatorKey(_:)`.
    var emulatorNames: [String: String] = [:]
    /// From `emulator -list-avds`.
    var avds: [String] = []
    var startingEmulators: Set<String> = []
    var stoppingEmulators: Set<String> = []
    var simulators: [SimulatorRow] = []
    var simulatorsAvailable: Bool?
    /// A state to show for a simulator while droidbar boots or shuts it down, by UDID.
    var simulatorTransitions: [String: String] = [:]

    // Port Reverses (stage 2)
    /// `adb reverse --list` per adb transport name, read on each refresh.
    var activeReverses: [String: [ReverseRule]] = [:]

    // App Windows, keyboard and mouse, Notification Mirroring (stage 5)
    /// Open App Windows by scrcpy pid. Several per Device, apart from `sessions`.
    var audioHelpers: [DeviceID: Int32] = [:]
    var appWindows: [Int32: AppWindowSession] = [:]
    /// `--list-apps` results per Device, kept for the session.
    var appLists: [DeviceID: [AndroidApp]] = [:]
    /// `scrcpy --otg` processes by Device, with whether Stop was chosen.
    var otgSessions: [DeviceID: OtgSession] = [:]
    /// The running `notification_enqueue` streams by Device.
    var notificationPauses = Set<String>()
    var notificationStreams: [DeviceID: NotificationStream] = [:]
    /// Events waiting for the 400 ms pause before `dumpsys notification` is read, by Device.
    var pendingNotifications: [DeviceID: [NotificationEnqueue]] = [:]
    var shownNotifications = NotificationDeduplicator()

    public init(configFile: ConfigFile, environment: Environment = Environment(),
                restartPolicy: MirrorRestartPolicy = MirrorRestartPolicy()) {
        self.env = environment
        self.restartPolicy = restartPolicy
        self.configManager = ConfigManager(file: configFile, mode: environment.allowsChanges ? .readWrite : .createOnly)
        self.tools = environment.resolver.resolveAll(configManager.config.tools)
    }

    // MARK: Observing

    /// Called with each new Snapshot that differs from the last one.
    public func setObserver(_ observer: (@Sendable (Snapshot) -> Void)?) {
        self.observer = observer
    }

    /// Called with things the app should tell the user about outside the menu.
    public func setEventHandler(_ handler: (@Sendable (ManagerEvent) -> Void)?) {
        eventHandler = handler
    }

    public func snapshot() -> Snapshot {
        makeSnapshot()
    }

    func publish() {
        let snapshot = makeSnapshot()
        guard snapshot != lastPublished else { return }
        lastPublished = snapshot
        observer?(snapshot)
    }

    // MARK: Triggers

    /// Launch: read settings, find running scrcpy windows, query adb, Auto-connect.
    public func start() async {
        await menuOpened()
    }

    /// The menu opened: re-read settings, query adb and the Virtual Devices side by side (a slow
    /// simctl never holds back the Device rows), then Auto-connect.
    public func menuOpened() async {
        reloadConfig()
        async let devices: Void = refreshDevicesAndMirrors()
        async let virtual: Void = refreshVirtualDevices()
        _ = await (devices, virtual)
        await autoConnect()
    }

    private func refreshDevicesAndMirrors() async {
        await refresh()
        await detectRunningMirrors()
    }

    /// Wake or network change: the user's earlier Disconnect no longer holds back Auto-connect.
    public func networkChanged() async {
        userDisconnected.removeAll()
        recentScanMisses.removeAll()
        notPaired.removeAll()
        await refresh()
        await autoConnect()
    }

    public func reloadConfig() {
        configManager.reload()
        tools = env.resolver.resolveAll(configManager.config.tools)
        publish()
    }

    // MARK: Querying adb

    /// Reads `adb devices -l`, identifies new connections, remembers Connected Devices, keeps one
    /// connection per Device and re-applies Pinned Ports.
    public func refresh() async {
        guard let adb = tools.url(.adb) else {
            connections = []
            publish()
            return
        }
        let result = await env.runner.run(adb, ["devices", "-l"], timeout: .seconds(8))
        guard result.succeeded else {
            log.error("adb devices failed: \(result.output, privacy: .public)")
            message = "adb devices failed" + (result.timedOut ? " (timed out)" : "")
            publish()
            return
        }
        setConnections(AdbParser.parseDevices(result.stdout))
        let ids = Set(connections.map(\.id))
        properties = properties.filter { ids.contains($0.key) }
        await nameEmulators(adb: adb)

        for connection in connections where connection.state.isOnline && properties[connection.id] == nil {
            let identify = await env.runner.run(adb, ["-s", connection.id, "shell", AdbParser.identifyScript], timeout: .seconds(8))
            if identify.succeeded {
                properties[connection.id] = AdbParser.parseIdentify(identify.stdout)
            }
        }
        publish()

        if env.allowsChanges {
            rememberConnectedDevices()
            await keepOneConnectionPerDevice(adb: adb)
            await applyPinnedPorts(adb: adb)
        }
        // Reads active reverses everywhere; applies missing ones only when changes are allowed.
        await syncPortReverses(adb: adb)
        for device in configManager.config.devices {
            guard let serial = adbSerial(for: .device(device.id)) else { batteries[device.id] = nil; continue }
            let result = await env.runner.run(adb, ["-s", serial, "shell", "dumpsys", "battery"], timeout: .seconds(3))
            batteries[device.id] = result.succeeded ? Battery(result.stdout) : nil
        }
        syncNotificationStreams()
        publish()
    }

    private func setConnections(_ all: [AdbConnection]) {
        connections = all.filter { !$0.isEmulator }
        emulatorConnections = all.filter(\.isEmulator)
    }

    func serial(of connection: AdbConnection) -> String? {
        properties[connection.id]?.serial ?? connection.serialHint
    }

    private func rememberConnectedDevices() {
        let identified = connections.compactMap { c -> (AdbConnection, DeviceProperties, String)? in
            guard c.state.isOnline, let p = properties[c.id], let s = p.serial else { return nil }
            return (c, p, s)
        }
        guard !identified.isEmpty else { return }
        configManager.update { config in
            for (connection, props, serial) in identified {
                config.recordConnection(serial: serial, ip: connection.ip ?? props.wifiIP,
                                        model: props.model, detectedKind: props.kind)
            }
        }
        for (_, _, serial) in identified { notPaired.remove(serial) }
    }

    private func keepOneConnectionPerDevice(adb: URL) async {
        let groups = Dictionary(grouping: connections.filter { serial(of: $0) != nil }) { serial(of: $0)! }
        var dropped = false
        for (serial, group) in groups where group.count > 1 {
            for connection in ConnectionChooser.choose(group).drop {
                log.info("dropping \(connection.id, privacy: .public) for \(serial, privacy: .private)")
                _ = await env.runner.run(adb, ["disconnect", connection.id], timeout: .seconds(5))
                dropped = true
            }
        }
        if dropped { await reloadConnections(adb: adb) }
    }

    /// Re-reads the connection list without the follow-up work of `refresh()`.
    private func reloadConnections(adb: URL) async {
        let result = await env.runner.run(adb, ["devices", "-l"], timeout: .seconds(8))
        guard result.succeeded else { return }
        setConnections(AdbParser.parseDevices(result.stdout))
    }

    /// Pinned Port: when on, and the Device is Connected another way but not listening on 5555,
    /// run `adb tcpip 5555`. Over Wireless debugging, then reconnect on :5555 and drop the old
    /// connection. Over USB the USB connection stays preferred, and :5555 is there once unplugged.
    private func applyPinnedPorts(adb: URL) async {
        for device in configManager.config.devices where device.pinnedPort {
            guard let serial = device.serial else { continue }
            let mine = connections.filter { self.serial(of: $0) == serial && $0.state.isOnline }
            guard let keep = ConnectionChooser.choose(mine).keep, keep.route != .pinnedPort,
                  !mine.contains(where: { $0.route == .pinnedPort }),
                  properties[keep.id]?.isListeningOnPinnedPort != true
            else { continue }
            log.info("applying Pinned Port via \(keep.route.rawValue, privacy: .public)")
            let result = await env.runner.run(adb, ["-s", keep.id, "tcpip", String(pinnedPortNumber)], timeout: .seconds(8))
            guard result.succeeded else {
                message = "Pinned Port failed for \(device.displayName)"
                continue
            }
            properties[keep.id] = nil
            if keep.route == .wirelessDebugging, let ip = keep.ip ?? device.lastIP {
                // adbd restarts; give it a moment before reconnecting.
                for _ in 0..<5 {
                    try? await Task.sleep(for: .seconds(1))
                    let out = await env.runner.run(adb, ["connect", "\(ip):\(pinnedPortNumber)"], timeout: .seconds(5))
                    if AdbParser.parseConnect(out.output) == .connected { break }
                }
                _ = await env.runner.run(adb, ["disconnect", keep.id], timeout: .seconds(5))
            }
            await reloadConnections(adb: adb)
        }
    }

    // MARK: Connecting

    /// Connects every Known and Pending Device with Auto-connect on that is not Connected.
    /// Coalesces: a request while one runs triggers one more pass afterwards.
    public func autoConnect() async {
        guard env.allowsChanges, tools.adb != nil else { return }
        if autoConnectRunning {
            autoConnectRequested = true
            return
        }
        autoConnectRunning = true
        defer { autoConnectRunning = false }
        repeat {
            autoConnectRequested = false
            let candidates = configManager.config.devices.filter { device in
                device.autoConnect && device.lastIP != nil && !userDisconnected.contains(device.id)
                    && !isConnected(device)
            }
            await withTaskGroup(of: Void.self) { group in
                for device in candidates {
                    group.addTask { await self.connect(device.id, userInitiated: false) }
                }
            }
        } while autoConnectRequested
    }

    /// Connects by the Device's last IP: `:5555` first, then a Scan of the Wireless debugging range.
    public func connect(_ id: DeviceID, userInitiated: Bool = true) async {
        guard env.allowsChanges, let adb = tools.url(.adb) else { return }
        guard let device = configManager.config.device(id) else { return }
        if userInitiated {
            userDisconnected.remove(id)
            message = nil
        }
        guard !isConnected(device), !connecting.contains(id) else { return }
        guard let ip = device.lastIP else {
            if userInitiated { message = "\(device.displayName) has no known IP address" }
            publish()
            return
        }
        connecting.insert(id)
        publish()
        let outcome = await connect(ip: ip, adb: adb, scanAllowed: userInitiated || !scannedRecently(ip))
        connecting.remove(id)
        switch outcome {
        case .connected:
            notPaired.remove(id)
            if userInitiated { touch(id) }
            await refresh()
        case .unauthorized:
            notPaired.insert(id)
            await refresh()
        case .unreachable:
            if userInitiated {
                message = "\(ip) did not answer. If it is on this network, allow Droidbar in System Settings › Privacy & Security › Local Network"
            }
        case .refused:
            if userInitiated { message = "No debugging port is open on \(ip). Turn on Wireless debugging" }
        case .failed(let reason):
            if userInitiated { message = "Could not connect to \(device.displayName): \(reason)" }
        }
        publish()
    }

    private func scannedRecently(_ ip: String) -> Bool {
        guard let when = recentScanMisses[ip] else { return false }
        return ContinuousClock.now - when < .seconds(60)
    }

    private func connect(ip: String, adb: URL, scanAllowed: Bool) async -> ConnectOutcome {
        let classic = await env.scanner.probe(ScanTarget(host: ip, port: pinnedPortNumber))
        switch classic {
        case .open:
            let outcome = await adbConnect(adb, ip: ip, port: pinnedPortNumber)
            if outcome == .connected || outcome == .unauthorized { return outcome }
        case .unreachable, .timedOut:
            return .unreachable // The host is off or away; a Scan would only time out.
        case .closed:
            break
        }
        let services = await env.runner.run(adb, ["mdns", "services"], timeout: .seconds(3))
        if services.succeeded {
            for port in AdbParser.wirelessPorts(services.stdout, host: ip) {
                let outcome = await adbConnect(adb, ip: ip, port: port)
                if outcome == .connected || outcome == .unauthorized { return outcome }
            }
        }
        guard scanAllowed else { return .refused }
        let ports = await env.scanner.openPorts(host: ip, ports: PortScanner.wirelessDebuggingPorts)
        var sawTrustRefusal = false
        var restartedServer = false
        for port in ports where port != pinnedPortNumber {
            var outcome = await adbConnect(adb, ip: ip, port: port)
            // We just reached this port ourselves, so "no route" from adb means its server cannot
            // use the local network (macOS grants that per launching app). A server started by
            // Droidbar inherits Droidbar's access, so restart it once and retry.
            if outcome == .unreachable, !restartedServer {
                restartedServer = true
                _ = await env.runner.run(adb, ["kill-server"], timeout: .seconds(5))
                _ = await env.runner.run(adb, ["start-server"], timeout: .seconds(10))
                outcome = await adbConnect(adb, ip: ip, port: port)
            }
            switch outcome {
            case .connected: return .connected
            case .unauthorized: sawTrustRefusal = true
            case .unreachable: return .failed("adb cannot reach the local network")
            default: continue
            }
        }
        if sawTrustRefusal { return .unauthorized }
        recentScanMisses[ip] = .now
        return ports.isEmpty ? .refused : .failed("no adb port answered")
    }

    private func adbConnect(_ adb: URL, ip: String, port: Int) async -> ConnectOutcome {
        let result = await env.runner.run(adb, ["connect", "\(ip):\(port)"], timeout: .seconds(8))
        return AdbParser.parseConnect(result.output)
    }

    /// Disconnects every network connection of the Device. USB cannot be disconnected.
    public func disconnect(_ id: DeviceID) async {
        guard env.allowsChanges, let adb = tools.url(.adb) else { return }
        userDisconnected.insert(id)
        for connection in connectionsFor(id) where connection.isNetwork {
            _ = await env.runner.run(adb, ["disconnect", connection.id], timeout: .seconds(5))
        }
        await refresh()
    }

    /// "Scan Network…": probes port 5555 across the Mac's /24 and connects to what answers.
    /// Only ever started by the user.
    public func scanNetwork() async {
        guard env.allowsChanges, let adb = tools.url(.adb), activity == nil else { return }
        guard let myIP = LocalNetwork.primaryIPv4() else {
            message = "No local network to scan"
            publish()
            return
        }
        activity = "Scanning network…"
        message = nil
        publish()
        let targets = LocalNetwork.subnetHosts(around: myIP).map { ScanTarget(host: $0, port: pinnedPortNumber) }
        let open = await env.scanner.scan(targets).filter { $0.value == .open }.map(\.key.host).sorted()
        var found = 0
        for ip in open {
            let outcome = await adbConnect(adb, ip: ip, port: pinnedPortNumber)
            guard outcome == .connected || outcome == .unauthorized else { continue }
            found += 1
            let known = configManager.config.devices.contains { $0.lastIP == ip }
            if !known { configManager.update { $0.addPendingDevice(ip: ip) } }
        }
        activity = nil
        message = found == 0 ? "Scan found no devices on port \(pinnedPortNumber)" : nil
        await refresh()
    }

    // MARK: Mirroring

    /// Clicking a Device row: connect then mirror, or mirror. Returns the scrcpy pid to bring
    /// to the front when the Device is already Mirroring.
    public func primaryAction(_ id: DeviceID) async -> Int32? {
        if let session = sessions[.device(id)] { return session.pid }
        await mirror(id, profile: nil)
        return nil
    }

    public func mirroringPID(_ id: DeviceID) -> Int32? { sessions[.device(id)]?.pid }

    /// Starts scrcpy for the Device with the named Profile (nil: its default), connecting first
    /// if needed.
    public func mirror(_ id: DeviceID, profile profileName: String?) async {
        pendingRestarts[.device(id)] = nil
        await startDeviceSession(id, profile: profileName, recording: false, restartAttempt: 0)
    }

    /// Records the Device with its default Profile into the recordings folder.
    public func record(_ id: DeviceID) async {
        pendingRestarts[.device(id)] = nil
        await startDeviceSession(id, profile: nil, recording: true, restartAttempt: 0)
    }

    /// Connects if needed, then starts scrcpy. Returns false when nothing was started.
    @discardableResult
    func startDeviceSession(_ id: DeviceID, profile profileName: String?, recording: Bool, restartAttempt: Int) async -> Bool {
        guard env.allowsChanges else { return false }
        guard tools.url(.adb) != nil, tools.url(.scrcpy) != nil else {
            message = "Mirroring needs adb and scrcpy"
            publish()
            return false
        }
        guard sessions[.device(id)] == nil else { return false }
        if restartAttempt == 0 { message = nil }
        if configManager.config.device(id).map(isConnected) != true {
            await connect(id, userInitiated: true)
        }
        // A Pending Device becomes a Known Device on connect; follow it by IP.
        let resolvedID = configManager.config.device(id) != nil ? id : knownIDAfterConnect(pendingID: id)
        guard let resolvedID, let device = configManager.config.device(resolvedID),
              let connection = ConnectionChooser.choose(connectionsFor(resolvedID)).keep
        else {
            publish()
            return false
        }
        let config = configManager.config
        guard let profile = profileName.flatMap(config.profile(named:)) ?? config.defaultProfile(for: device) else {
            message = "No Profiles in the config file"
            publish()
            return false
        }
        let started = launch(.device(resolvedID), adbSerial: connection.id, name: device.displayName, profile: profile,
                             overrides: device.overrides, recording: recording, restartAttempt: restartAttempt)
        if started { touch(resolvedID) }
        publish()
        return started
    }

    /// Spawns scrcpy for an adb connection and tracks it. Sets `message` on failure.
    func launch(_ target: AndroidTarget, adbSerial: String, name: String, profile: Profile, overrides: MirrorOverrides,
                recording: Bool, restartAttempt: Int) -> Bool {
        guard sessions[target] == nil, let adb = tools.url(.adb), let scrcpy = tools.url(.scrcpy) else { return false }
        let config = configManager.config
        // A recording needs the screen: a Profile without one (Listen, Camera) records with Everyday.
        let profile = recording && !profile.showsScreen
            ? config.profiles.first { $0.name == Profile.everydayName && $0.showsScreen } ?? config.profiles.first(where: \.showsScreen) ?? profile
            : profile
        let context = ScrcpyArguments.Context(nickname: name, adbSerial: adbSerial, recordingsFolder: config.recordingsFolder,
                                              windowHeight: env.mirrorWindowHeight())
        var args = recording
            ? ScrcpyArguments.buildRecording(profile: profile, overrides: overrides, context: context,
                                             path: RecordingPath.make(folder: config.recordingsFolder, name: name))
            : ScrcpyArguments.build(profile: profile, overrides: overrides, context: context)
        if case let .device(id) = target, config.device(id)?.everyday30 == true, profile.name == Profile.everydayName {
            ScrcpyArguments.set(&args, "--max-fps", value: "30")
        }
        let wantsAudio = ScrcpyArguments.playsAudio(args)
        if case let .device(id) = target, wantsAudio, audioOwner(id) != nil {
            guard !ScrcpyArguments.isWindowless(args) else {
                message = "Another window is playing this Device’s sound"
                publish()
                return false
            }
            args.append("--no-audio")
        }
        let recordingPath = RecordingPath.recordedFile(in: args)
        if let folder = ScrcpyArguments.recordingDirectory(in: args) {
            do {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            } catch {
                message = "Could not create \(folder): \(error.localizedDescription)"
                return false
            }
        }
        let logFile = scrcpyLogFile(Self.logName(target))
        let logOffset = Self.fileSize(logFile)
        do {
            let pid = try spawnScrcpy(scrcpy, adb: adb, arguments: args, logFile: logFile)
            log.info("scrcpy \(pid) started with \(args.joined(separator: " "), privacy: .private)")
            track(pid: pid, for: target, session: MirrorSession(pid: pid, adbSerial: adbSerial, profile: profile.name,
                                                                recordingPath: recordingPath, restartAttempt: restartAttempt,
                                                                logFile: logFile, logOffset: logOffset,
                                                                windowless: ScrcpyArguments.isWindowless(args),
                                                                audio: ScrcpyArguments.playsAudio(args), wantsAudio: wantsAudio))
            eventHandler?(.sessionStarted(name: name, pid: pid, attempt: restartAttempt))
            return true
        } catch {
            message = "Could not start scrcpy: \(error)"
            return false
        }
    }

    /// `~/Library/Logs/Droidbar/scrcpy-<name>.log`, or nil when output is discarded.
    func scrcpyLogFile(_ name: String) -> URL? {
        env.logDirectory.map { dir -> URL in
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("scrcpy-\(ScrcpyArguments.fileSafe(name)).log")
        }
    }

    /// Starts scrcpy detached, with `ADB` set, its output appended to `logFile`.
    /// `icon`: a PNG scrcpy shows as the window's (and so its Dock) icon.
    func spawnScrcpy(_ scrcpy: URL, adb: URL, arguments: [String], logFile: URL?, icon: URL? = nil) throws -> Int32 {
        var environment = ProcessInfo.processInfo.environment
        environment["ADB"] = adb.path
        if let icon { environment["SCRCPY_ICON_PATH"] = icon.path }
        return try DetachedProcess.spawn(scrcpy, arguments: arguments, environment: environment, logFile: logFile)
    }

    static func fileSize(_ url: URL?) -> UInt64 {
        guard let url, let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber else { return 0 }
        return size.uint64Value
    }

    /// What scrcpy wrote to `url` after `offset`, at most the last 64 KB of it.
    static func logTail(_ url: URL?, from offset: UInt64) -> String {
        guard let url, let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        let start = max(offset, end > 65536 ? end - 65536 : 0)
        guard end > start, (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func logName(_ target: AndroidTarget) -> String {
        switch target {
        case let .device(id): id
        case let .emulator(avd): "emulator-" + avd
        }
    }

    func knownIDAfterConnect(pendingID: DeviceID) -> DeviceID? {
        guard pendingID.hasPrefix("pending:") else { return nil }
        let ip = String(pendingID.dropFirst("pending:".count))
        return configManager.config.devices.first { $0.lastIP == ip && !$0.isPending }?.id
    }

    /// Mirrors every Connected Device that is not Mirroring, with its default Profile.
    public func mirrorAll() async {
        let ids = configManager.config.devices.filter { isConnected($0) && sessions[.device($0.id)] == nil }.map(\.id)
        for id in ids { await mirror(id, profile: nil) }
    }

    public func stopMirroring(_ id: DeviceID) {
        stop(.device(id))
    }

    /// Ends a session with SIGTERM, which scrcpy handles like closing its window: a recording is
    /// finalized, and the exit status is 0. Also cancels a restart that is waiting.
    public func stop(_ target: AndroidTarget) {
        pendingRestarts[target] = nil
        guard var session = sessions[target] else {
            publish()
            return
        }
        session.stopRequested = true
        sessions[target] = session
        kill(session.pid, SIGTERM)
        if session.windowless {
            // Measured with scrcpy 5.1 and `--no-video`: neither SIGTERM nor SIGINT ends it, since
            // nothing wakes its event loop. With no window and no recording there is nothing to
            // finish, and SIGKILL also ends its adb and server processes.
            let pid = session.pid
            Task { [weak self] in
                try? await Task.sleep(for: Self.windowlessStopGrace)
                await self?.forceStop(target, pid: pid)
            }
        }
        publish()
    }

    static let windowlessStopGrace: Duration = .seconds(2)

    private func forceStop(_ target: AndroidTarget, pid: Int32) {
        guard sessions[target]?.pid == pid else { return }
        log.info("scrcpy \(pid) has no window and ignored SIGTERM; sending SIGKILL")
        kill(pid, SIGKILL)
    }

    /// Ends every Mirroring session, App Window and keyboard-and-mouse session.
    public func stopAllMirroring() {
        pendingRestarts.removeAll()
        for target in sessions.keys { stop(target) }
        for pid in appWindows.keys { closeAppWindow(pid) }
        for id in otgSessions.keys { stopKeyboardAndMouse(id) }
        publish()
    }

    /// Finds scrcpy processes already running (for example from before droidbar launched) and
    /// shows their Devices as Mirroring.
    public func detectRunningMirrors() async {
        let ps = await env.runner.run(URL(fileURLWithPath: "/bin/ps"), ScrcpyProcessParser.psArguments, timeout: .seconds(3))
        guard ps.succeeded else { return }
        let tracked = Set(sessions.values.map(\.pid)).union(audioHelpers.values).union(appWindows.keys)
        for process in ScrcpyProcessParser.parse(ps.stdout) where !tracked.contains(process.pid) {
            guard let target = target(forAdbSerial: process.adbSerial) else { continue }
            if sessions[target] == nil {
                track(pid: process.pid, for: target, session: MirrorSession(pid: process.pid, adbSerial: process.adbSerial))
            }
        }
        publish()
    }

    private func target(forAdbSerial adbSerial: String?) -> AndroidTarget? {
        if let adbSerial, let emulator = emulatorConnections.first(where: { $0.id == adbSerial }),
           let avd = emulatorNames[emulatorKey(emulator)] {
            return .emulator(avd)
        }
        return deviceID(forAdbSerial: adbSerial).map(AndroidTarget.device)
    }

    private func deviceID(forAdbSerial adbSerial: String?) -> DeviceID? {
        let devices = configManager.config.devices
        guard let adbSerial else {
            // scrcpy without a serial mirrors the only Device; attribute it when that is unambiguous.
            let connected = devices.filter(isConnected)
            return connected.count == 1 ? connected[0].id : nil
        }
        if let connection = connections.first(where: { $0.id == adbSerial }), let serial = serial(of: connection),
           devices.contains(where: { $0.serial == serial }) {
            return serial
        }
        if devices.contains(where: { $0.serial == adbSerial }) { return adbSerial }
        if let (ip, _) = AdbParser.splitAddress(adbSerial) {
            return devices.first { $0.lastIP == ip }?.id
        }
        return nil
    }

    private func track(pid: Int32, for target: AndroidTarget, session: MirrorSession) {
        sessions[target] = session
        exitWatcher.watch(pid) { [weak self] status in
            guard let self else { return }
            Task { await self.mirroringEnded(target, pid: pid, status: status) }
        }
    }

    func mirroringEnded(_ target: AndroidTarget, pid: Int32, status: Int32?) async {
        guard let session = sessions[target], session.pid == pid else { return }
        sessions[target] = nil
        if case let .device(id) = target { reconcileAudio(id) }
        let name = displayName(of: target)
        if let path = session.recordingPath {
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
            log.notice("recording \(pid) ended with \(status ?? -1), \(size) bytes")
            eventHandler?(.recordingFinished(path: path, saved: size > 0, cleanExit: status == 0, name: name))
        }
        let failed = MirrorRestartPolicy.isFailure(status) && !session.stopRequested
        let logText = failed ? Self.logTail(session.logFile, from: session.logOffset) : ""
        let reason = ScrcpyFailure.reason(fromLog: logText)
        let decision = restartPolicy.decide(exitStatus: status, stoppedByUser: session.stopRequested,
                                            isRecording: session.recordingPath != nil, previousAttempts: session.restartAttempt,
                                            ranFor: ContinuousClock.now - session.startedAt,
                                            serverError: ScrcpyFailure.hasServerError(logText))
        eventHandler?(.sessionEnded(name: name, pid: pid, status: status, decision: decision))
        if let status, status != 0 {
            log.notice("scrcpy \(pid) exited with \(status): \(String(describing: decision), privacy: .public); \(reason ?? "no reason in log", privacy: .public)")
        }
        let because = reason.map { ": \($0)" } ?? " (\(status ?? -1))"
        switch decision {
        case .failedToStart:
            let profile = session.profile.map { "\($0) could not start on \(name)" } ?? "Mirroring \(name) could not start"
            message = profile + (reason.map { ": \($0)" } ?? " (scrcpy exited with \(status ?? -1))")
            publish()
            eventHandler?(.mirroringFailed(name: name, detail: message ?? ""))
        case .stay:
            if failed { message = "Mirroring \(name) ended with an error" + because }
            publish()
        case .giveUp:
            message = "Mirroring \(name) failed again (\(status ?? -1)); gave up after \(restartPolicy.maxAttempts) restarts"
            publish()
            eventHandler?(.mirroringGaveUp(name: name, detail: message ?? ""))
        case let .restart(attempt, delay):
            message = "Mirroring \(name) ended with an error\(because); restarting (\(attempt) of \(restartPolicy.maxAttempts))"
            pendingRestarts[target] = attempt
            publish()
            try? await Task.sleep(for: delay)
            // Stop Mirroring, or a new session the user started, cancels the restart.
            guard pendingRestarts[target] == attempt, sessions[target] == nil else { return }
            pendingRestarts[target] = nil
            await restart(target, profile: session.profile, attempt: attempt, status: status)
        }
    }

    /// Reconnects if needed and starts the session again with the same Profile. A failed start
    /// counts as a failed attempt, so a Device that is gone is given up on after the last try.
    private func restart(_ target: AndroidTarget, profile: String?, attempt: Int, status: Int32?) async {
        log.info("restarting \(Self.logName(target), privacy: .private), attempt \(attempt)")
        await refresh()
        let started: Bool
        switch target {
        case let .device(id):
            started = await startDeviceSession(id, profile: profile, recording: false, restartAttempt: attempt)
        case let .emulator(avd):
            started = startEmulatorSession(avd, profile: profile, recording: false, restartAttempt: attempt)
        }
        guard !started else { return }
        // Treat a start that did not happen like a session that failed at once.
        let next = restartPolicy.decide(exitStatus: 1, stoppedByUser: false, isRecording: false,
                                        previousAttempts: attempt, ranFor: .zero)
        let name = displayName(of: target)
        switch next {
        case let .restart(nextAttempt, delay):
            message = "Could not restart Mirroring \(name); retrying (\(nextAttempt) of \(restartPolicy.maxAttempts))"
            pendingRestarts[target] = nextAttempt
            publish()
            try? await Task.sleep(for: delay)
            guard pendingRestarts[target] == nextAttempt, sessions[target] == nil else { return }
            pendingRestarts[target] = nil
            await restart(target, profile: profile, attempt: nextAttempt, status: status)
        default:
            message = "Mirroring \(name) could not be restarted; gave up after \(restartPolicy.maxAttempts) tries"
            publish()
            eventHandler?(.mirroringGaveUp(name: name, detail: message ?? ""))
        }
    }

    func displayName(of target: AndroidTarget) -> String {
        switch target {
        case let .device(id): configManager.config.device(id)?.displayName ?? id
        case let .emulator(avd): avd
        }
    }

    // MARK: Settings

    /// Saves a Pending Device for `ip` and tries to connect to it.
    public func addDevice(ip: String) async {
        guard env.allowsChanges else { return }
        var id: DeviceID = ""
        configManager.update { id = $0.addPendingDevice(ip: ip) }
        publish()
        await connect(id, userInitiated: true)
    }

    public func rename(_ id: DeviceID, to nickname: String) {
        change(id) { $0.nickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    public func forget(_ id: DeviceID) {
        guard env.allowsChanges else { return }
        configManager.update { $0.forget(id) }
        publish()
    }

    public func setDefaultProfile(_ id: DeviceID, _ profile: String) { change(id) { $0.profile = profile } }
    public func setMaxSize(_ id: DeviceID, _ size: Int?) { change(id) { $0.overrides.maxSize = size } }
    public func toggleAudio(_ id: DeviceID) { toggle(id, .audio) }
    public func toggleAlwaysOnTop(_ id: DeviceID) { toggle(id, .alwaysOnTop) }
    public func toggleScreenOff(_ id: DeviceID) { toggle(id, .screenOff) }
    public func toggleStayAwake(_ id: DeviceID) { toggle(id, .stayAwake) }

    /// Sets the override to the opposite of what the menu shows (the default Profile plus the
    /// override), or unsets it when that is what the Profile says anyway.
    public func toggle(_ id: DeviceID, _ which: MirrorOverrides.Switch) {
        guard env.allowsChanges else { return }
        configManager.update { config in
            guard let device = config.device(id) else { return }
            let profile = config.defaultProfile(for: device)
            config.updateDevice(id) { $0.overrides.toggle(which, profile: profile) }
        }
        publish()
    }

    public func toggleAutoConnect(_ id: DeviceID) async {
        change(id) { $0.autoConnect.toggle() }
        if configManager.config.device(id)?.autoConnect == true { await connect(id, userInitiated: false) }
    }

    public func togglePinnedPort(_ id: DeviceID) async {
        change(id) { $0.pinnedPort.toggle() }
        if configManager.config.device(id)?.pinnedPort == true { await refresh() }
    }

    func change(_ id: DeviceID, _ body: @escaping (inout DeviceConfig) -> Void) {
        guard env.allowsChanges else { return }
        configManager.update { $0.updateDevice(id, body) }
        publish()
    }

    func touch(_ id: DeviceID) {
        let now = Date()
        configManager.update { $0.updateDevice(id) { $0.lastUsed = now } }
    }

    // MARK: Building the Snapshot

    /// Connections that belong to a configured Device: by identified serial, by the serial in the
    /// transport name, or (for connections not yet identified) by IP.
    func connectionsFor(_ id: DeviceID) -> [AdbConnection] {
        guard let device = configManager.config.device(id) else {
            return connections.filter { "adb:" + $0.id == id }
        }
        return connections.filter { belongs($0, to: device) }
    }

    func belongs(_ connection: AdbConnection, to device: DeviceConfig) -> Bool {
        if let serial = serial(of: connection) {
            if let mine = device.serial { return serial == mine }
            // A Pending Device has no serial: an identified connection on its IP is not it once
            // another Device owns that serial.
            if configManager.config.devices.contains(where: { $0.serial == serial }) { return false }
        }
        guard let ip = connection.ip else { return false }
        return ip == device.lastIP
    }

    func isConnected(_ device: DeviceConfig) -> Bool {
        connections.contains { $0.state.isOnline && belongs($0, to: device) }
    }

    private func makeSnapshot() -> Snapshot {
        let config = configManager.config
        var claimed = Set<String>()
        var rows: [DeviceRow] = []

        for device in config.devices {
            let mine = connections.filter { belongs($0, to: device) }
            claimed.formUnion(mine.map(\.id))
            let best = ConnectionChooser.best(mine)
            let session = sessions[.device(device.id)]
            let status: DeviceStatus
            if session != nil {
                status = .mirroring
            } else if connecting.contains(device.id) || pendingRestarts[.device(device.id)] != nil {
                status = .connecting
            } else if let best, best.state.isOnline {
                status = .connected
            } else if mine.contains(where: { $0.state == .unauthorized || $0.state == .authorizing }) {
                status = .unauthorized
            } else if notPaired.contains(device.id) {
                status = .notPaired
            } else if !mine.isEmpty {
                status = .offline
            } else {
                status = device.isPending ? .pending : .notConnected
            }
            let props = best.flatMap { properties[$0.id] }
            let kind = device.kind ?? props?.kind ?? device.detectedKind ?? .phone
            let active = best.flatMap { activeReverses[$0.id] } ?? []
            var row = DeviceRow(
                id: device.id,
                name: device.displayName,
                serial: device.serial,
                kind: kind,
                kindOverridden: device.kind != nil,
                status: status,
                route: best?.route,
                adbSerial: best?.id,
                address: best?.ip.flatMap { ip in best?.port.map { "\(ip):\($0)" } } ?? device.lastIP,
                isRemembered: true,
                isPending: device.isPending,
                autoConnect: device.autoConnect,
                pinnedPort: device.pinnedPort,
                defaultProfile: config.defaultProfile(for: device)?.name,
                overrides: device.overrides,
                lastUsed: device.lastUsed,
                mirroringPID: session?.pid
            )
            row.effective = device.overrides.effective(for: config.defaultProfile(for: device))
            row.notifications = device.notifications
            row.battery = batteries[device.id]
            row.mutedPackages = device.mutedPackages
            row.cameraZoom = device.cameraZoom
            row.everyday30 = device.everyday30
            row.notificationsStreaming = notificationStreams[device.id] != nil
            row.pinnedApps = device.pinnedApps
            row.recentApps = device.recentAppsToShow
            row.keyboardAndMouse = otgSessions[device.id].map { $0.stopRequested ? .stopping : .running }
            row.isRecording = session?.recordingPath != nil
            row.isStopping = session?.stopRequested == true
            row.portReverses = PortReverses.rows(shared: config.portReverses, own: device.portReverses, active: active)
            rows.append(row)
        }

        // Connections adb sees that no configured Device claims (not yet identified, or
        // `--dump-state`, which never saves).
        let unclaimed = connections.filter { !claimed.contains($0.id) }
        let bySerial = Dictionary(grouping: unclaimed) { serial(of: $0) ?? $0.id }
        for (key, group) in bySerial {
            guard let best = ConnectionChooser.best(group) else { continue }
            let props = properties[best.id]
            let status: DeviceStatus = switch best.state {
            case .device: .connected
            case .unauthorized, .authorizing: .unauthorized
            default: .offline
            }
            var row = DeviceRow(
                id: "adb:" + best.id,
                name: props?.model ?? best.model?.replacingOccurrences(of: "_", with: " ") ?? key,
                serial: props?.serial ?? best.serialHint,
                kind: props?.kind ?? .phone,
                kindOverridden: false,
                status: status,
                route: best.route,
                adbSerial: best.id,
                address: best.ip.flatMap { ip in best.port.map { "\(ip):\($0)" } },
                isRemembered: false,
                isPending: false,
                autoConnect: false,
                pinnedPort: false,
                defaultProfile: nil,
                overrides: MirrorOverrides(),
                lastUsed: nil,
                mirroringPID: nil
            )
            row.portReverses = PortReverses.rows(shared: config.portReverses, own: [], active: activeReverses[best.id] ?? [])
            rows.append(row)
        }

        var snapshot = Snapshot(
            configPath: configManager.file.url.path,
            configProblem: configManager.problem,
            tools: Tool.allCases.map { ToolStatus(tool: $0, path: tools[$0], installHint: $0.installHint) },
            devices: Snapshot.sorted(rows),
            profiles: config.profiles.map(ProfileSummary.init),
            activity: activity,
            message: message
        )
        snapshot.emulators = emulatorRows(shared: config.portReverses)
        snapshot.simulators = simulators.map { sim in
            var sim = sim
            if let state = simulatorTransitions[sim.udid] { sim.state = state }
            return sim
        }
        snapshot.simulatorsAvailable = simulatorsAvailable
        snapshot.sharedPortReverses = config.portReverses
        snapshot.customCommands = config.customCommands
        snapshot.appWindows = appWindows.values.sorted { $0.openedAt < $1.openedAt }.map(\.row)
        return snapshot
    }
}

extension DeviceManager {
    public func toggleEveryday30(_ id: DeviceID) {
        change(id) { $0.everyday30.toggle() }
        publish()
    }
}

extension DeviceManager {
    public func setCameraZoom(_ id: DeviceID, zoom: CameraZoom) {
        change(id) { $0.cameraZoom = zoom }
    }

    @discardableResult
    public func startMedia(_ id: DeviceID, mode: MediaMode) -> Bool {
        let target = AndroidTarget.device(id)
        guard let serial = adbSerial(for: target), sessions[target] == nil else { return false }
        let started = launch(target, adbSerial: serial, name: displayName(of: target),
                             profile: Profile(name: mode.title, options: mode.options(zoom: configManager.config.device(id)?.cameraZoom ?? .normal)),
                             overrides: MirrorOverrides(), recording: false, restartAttempt: restartPolicy.maxAttempts)
        publish()
        return started
    }
}

extension DeviceManager {
    public func recordBackground(_ id: DeviceID, seconds: Int?) {
        let config = configManager.config
        guard let device = config.device(id), let serial = adbSerial(for: .device(id)),
              let selected = config.defaultProfile(for: device),
              let profile = selected.showsScreen ? selected : config.everydayProfile else { return }
        _ = launch(.device(id), adbSerial: serial, name: device.displayName,
                   profile: profile.backgroundRecording(seconds: seconds), overrides: device.overrides,
                   recording: true, restartAttempt: 0)
        publish()
    }
}
