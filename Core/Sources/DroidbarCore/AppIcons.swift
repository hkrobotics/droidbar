import Foundation

/// Reads app icons from a Device with a small helper (`Helper/AppIcons.java`, built into
/// `droidbar-icons.dex`): pushed to the Device's temporary folder and run once as the shell user.
/// Nothing is installed and nothing keeps running.
public enum AppIconFetcher {
    public static let remotePath = "/data/local/tmp/droidbar-icons.dex"
    /// Icons are asked for at this many pixels a side: sharp at menu and list sizes on Retina.
    public static let pixelSize = 96

    public static func pushArguments(adbSerial: String, helper: URL) -> [String] {
        ["-s", adbSerial, "push", helper.path, remotePath]
    }

    /// `adb -s <serial> exec-out CLASSPATH=<helper> app_process / droidbar.AppIcons <size> <package>…`.
    /// Anything that is not a package name is dropped: the list becomes a shell command line.
    public static func fetchArguments(adbSerial: String, packages: [String]) -> [String] {
        let safe = packages.filter { AppListParser.isPackage(Substring($0)) }
        return ["-s", adbSerial, "exec-out",
                "CLASSPATH=\(remotePath) app_process / droidbar.AppIcons \(pixelSize) " + safe.joined(separator: " ")]
    }

    /// Reads the helper's `droidbar-icon\t<package>\t<base64 PNG>` lines. Other lines (some systems
    /// print their own warnings into the output) and packages with no icon are skipped.
    public static func parse(_ output: String) -> [String: Data] {
        var icons: [String: Data] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, fields[0] == "droidbar-icon", AppListParser.isPackage(fields[1]),
                  let png = Data(base64Encoded: String(fields[2])), png.starts(with: [0x89, 0x50, 0x4E, 0x47])
            else { continue }
            icons[String(fields[1])] = png
        }
        return icons
    }
}

/// App icons on disk: `<directory>/<device>/<package>.png`.
public struct AppIconCache: Sendable {
    public var directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `~/Library/Caches/Droidbar/icons`.
    public static var standard: AppIconCache? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            .map { AppIconCache(directory: $0.appendingPathComponent("Droidbar/icons", isDirectory: true)) }
    }

    public func url(device: DeviceID, package: String) -> URL {
        directory.appendingPathComponent(ScrcpyArguments.fileSafe(device), isDirectory: true)
            .appendingPathComponent(ScrcpyArguments.fileSafe(package) + ".png")
    }

    public func has(device: DeviceID, package: String) -> Bool {
        FileManager.default.fileExists(atPath: url(device: device, package: package).path)
    }

    public func store(_ png: Data, device: DeviceID, package: String) {
        let file = url(device: device, package: package)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? png.write(to: file, options: .atomic)
    }
}

extension DeviceManager {
    /// Reads the icons of these apps from the Device into the icon cache, skipping the ones
    /// already there unless `refresh`. Returns how many were written. Does nothing without the
    /// helper or the cache (tests, `--dump-state`), or when the Device is not connected.
    @discardableResult
    public func loadAppIcons(_ id: DeviceID, packages: [String], refresh: Bool = false) async -> Int {
        guard let helper = env.iconHelper, let cache = env.iconCache, let adb = tools.url(.adb) else { return 0 }
        let wanted = Array(Set(packages)).sorted().filter { refresh || !cache.has(device: id, package: $0) }
        guard !wanted.isEmpty, let serial = adbSerial(for: appTarget(id)) else { return 0 }
        let pushed = await env.runner.run(adb, AppIconFetcher.pushArguments(adbSerial: serial, helper: helper), timeout: .seconds(10))
        guard pushed.succeeded else {
            log.notice("Could not push the icon helper: \(pushed.output, privacy: .public)")
            return 0
        }
        let result = await env.runner.run(adb, AppIconFetcher.fetchArguments(adbSerial: serial, packages: wanted),
                                          timeout: .seconds(60))
        let icons = AppIconFetcher.parse(result.stdout)
        for (package, png) in icons { cache.store(png, device: id, package: package) }
        if icons.isEmpty { log.notice("The icon helper returned no icons for \(wanted.count) apps") }
        return icons.count
    }

    /// The cached icon file of an app, if it has been read.
    func cachedIcon(_ id: DeviceID, package: String) -> URL? {
        guard let cache = env.iconCache, cache.has(device: id, package: package) else { return nil }
        return cache.url(device: id, package: package)
    }
}
