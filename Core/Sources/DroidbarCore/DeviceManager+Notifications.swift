import Foundation

/// A running `adb logcat` stream of `notification_enqueue` events for one Device.
struct NotificationStream {
    var adbSerial: String
    var stream: LineStream
    var task: Task<Void, Never>

    var lastLookup: ContinuousClock.Instant?

    static func deadline(after event: ContinuousClock.Instant, lastLookup: ContinuousClock.Instant?) -> ContinuousClock.Instant {
        if let lastLookup, lastLookup + .seconds(2) > event {
            return lastLookup + .seconds(2)
        }
        return event + .milliseconds(400)
    }

    var identity: ObjectIdentifier { ObjectIdentifier(stream) }
}

// MARK: Notification Mirroring (stage 5)

/// While a Device with Notification Mirroring on is Connected, one long-running logcat stream
/// is read line by line; nothing polls. Each `notification_enqueue` line is the Device announcing
/// a notification. After a short pause that gathers a burst, one `dumpsys notification` gives the
/// title and text. Contents are never logged, saved or put in a Snapshot.
extension DeviceManager {
    public func muteApp(_ id: DeviceID, package: String) {
        change(id) {
            if !$0.mutedPackages.contains(package) { $0.mutedPackages.append(package) }
        }
        publish()
    }

    public func mute(_ id: DeviceID, packages: String) {
        let names = packages.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        change(id) { $0.mutedPackages = names }
        publish()
    }

    public func pauseNotifications(_ reason: String, paused: Bool) {
        if paused { notificationPauses.insert(reason) } else { notificationPauses.remove(reason) }
        syncNotificationStreams()
        publish()
    }

    public func toggleNotifications(_ id: DeviceID) {
        change(id) { $0.notifications.toggle() }
        syncNotificationStreams()
        publish()
    }

    /// Starts a stream for each Connected Device with Notification Mirroring on, and stops the
    /// others. A stream whose connection changed is restarted on the new one. Called after each
    /// refresh (launch, menu open, wake, network change) and when the switch changes.
    func syncNotificationStreams() {
        guard env.allowsChanges, let adb = tools.url(.adb) else { return }
        var wanted: [DeviceID: String] = [:]
        for device in configManager.config.devices where device.notifications && notificationPauses.isEmpty {
            if let serial = adbSerial(for: .device(device.id)) { wanted[device.id] = serial }
        }
        for (id, current) in notificationStreams where wanted[id] != current.adbSerial || !current.stream.isRunning {
            stopNotificationStream(id)
        }
        for (id, serial) in wanted where notificationStreams[id] == nil {
            startNotificationStream(id, adbSerial: serial, adb: adb)
        }
    }

    /// Starts a stream for a Device or a running emulator (`emulator:<avd>`) whatever its switch
    /// says, for `--run-action watch-notifications`. The next refresh stops it again unless the
    /// switch is on. Returns false when the target is not connected.
    public func watchNotifications(_ id: DeviceID) -> Bool {
        guard env.allowsChanges, let adb = tools.url(.adb), let serial = adbSerial(for: appTarget(id)) else { return false }
        if notificationStreams[id] == nil { startNotificationStream(id, adbSerial: serial, adb: adb) }
        return notificationStreams[id] != nil
    }

    private func startNotificationStream(_ id: DeviceID, adbSerial: String, adb: URL) {
        let stream: LineStream
        do {
            stream = try env.lineStream(adb, NotificationEnqueue.logcatArguments(adbSerial: adbSerial, since: Date()))
        } catch {
            log.error("could not start the notification stream: \(error.localizedDescription, privacy: .public)")
            return
        }
        let identity = ObjectIdentifier(stream)
        let task = Task { [weak self, stream] in
            for await line in stream.lines {
                await self?.notificationLine(id, line)
            }
            await self?.notificationStreamEnded(id, identity: identity)
        }
        notificationStreams[id] = NotificationStream(adbSerial: adbSerial, stream: stream, task: task)
        log.info("notification stream started")
    }

    func stopNotificationStream(_ id: DeviceID) {
        guard let current = notificationStreams.removeValue(forKey: id) else { return }
        current.stream.stop()
        current.task.cancel()
        pendingNotifications[id] = nil
        log.info("notification stream stopped")
    }

    /// Stops every stream (for tests and `--run-action`).
    public func stopAllNotificationStreams() {
        for id in notificationStreams.keys { stopNotificationStream(id) }
        publish()
    }

    private func notificationStreamEnded(_ id: DeviceID, identity: ObjectIdentifier) {
        // The Device went away or adb ended; the next refresh starts a new stream if it is back.
        guard notificationStreams[id]?.identity == identity else { return }
        notificationStreams[id] = nil
        pendingNotifications[id] = nil
        log.info("notification stream ended")
        publish()
    }

    func notificationLine(_ id: DeviceID, _ line: String) async {
        guard let event = NotificationEnqueue.parse(line), event.isShowable, !Task.isCancelled,
              configManager.config.device(id)?.mutedPackages.contains(event.package) != true else { return }
        let first = pendingNotifications[id, default: []].isEmpty
        pendingNotifications[id, default: []].append(event)
        guard first, let identity = notificationStreams[id]?.identity else { return }
        let deadline = NotificationStream.deadline(after: .now, lastLookup: notificationStreams[id]?.lastLookup)
        Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard notificationStreams[id]?.identity == identity else { return }
            await flushNotifications(id)
        }
    }

    private func flushNotifications(_ id: DeviceID) async {
        let identity = notificationStreams[id]?.identity
        let events = pendingNotifications.removeValue(forKey: id) ?? []
        guard !events.isEmpty, let adb = tools.url(.adb), let serial = notificationStreams[id]?.adbSerial else { return }
        notificationStreams[id]?.lastLookup = .now
        let result = await env.runner.run(adb, ["-s", serial] + NotificationRecord.dumpsysArguments, timeout: .seconds(10))
        guard result.succeeded else {
            log.error("dumpsys notification failed with \(result.exitCode)")
            return
        }
        guard notificationStreams[id]?.identity == identity else { return }
        let records = NotificationRecord.parse(result.stdout)
        let deviceName = displayName(of: appTarget(id))
        // The last event per key wins: an app that posts and updates at once is shown once.
        var latest: [String: NotificationEnqueue] = [:]
        var order: [String] = []
        for event in events {
            if latest[event.key] == nil { order.append(event.key) }
            latest[event.key] = event
        }
        var shown = 0
        for key in order {
            guard let event = latest[key], configManager.config.device(id)?.mutedPackages.contains(event.package) != true,
                  let notification = MirroredNotification.make(event: event, record: NotificationRecord.match(event, in: records),
                                                                 deviceID: id, deviceName: deviceName,
                                                                 appName: appName(for: event.package, on: id)),
                  shownNotifications.isNew(notification)
            else { continue }
            shown += 1
            eventHandler?(.notification(notification))
        }
        log.info("notifications: \(events.count) events, \(shown) shown")
    }

    /// The Devices with a running stream.
    public func notificationStreamDevices() -> [DeviceID] { Array(notificationStreams.keys) }
}
