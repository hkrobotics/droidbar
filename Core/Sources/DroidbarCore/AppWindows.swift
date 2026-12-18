import CoreGraphics
import Foundation

/// An app installed on a Device, from `scrcpy --list-apps`.
public struct AndroidApp: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var name: String
    public var package: String
    /// Marked `*` by scrcpy: part of the system image rather than installed by the user.
    public var isSystem: Bool

    public var id: String { package }

    public init(name: String, package: String, isSystem: Bool) {
        self.name = name
        self.package = package
        self.isSystem = isSystem
    }

    public var ref: AppRef { AppRef(package: package, name: name) }
}

public enum AppListParser {
    /// `scrcpy -s <serial> --list-apps`. Takes about 5 s on a phone.
    public static func arguments(adbSerial: String) -> [String] {
        ["--serial=\(adbSerial)", "--list-apps"]
    }

    /// Reads lines like ` * Calculator      com.miui.calculator` (`*`: system app) and
    /// ` - Amazon Shopping     in.amazon.mShop.android.shopping` (`-`: user app). Names may contain
    /// spaces; the package is the last word. Everything else scrcpy prints is ignored.
    /// Sorted: user apps first, then by name.
    public static func parse(_ output: String) -> [AndroidApp] {
        var seen = Set<String>()
        let apps = output.split(whereSeparator: \.isNewline).compactMap { line -> AndroidApp? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("* ") || trimmed.hasPrefix("- ") else { return nil }
            let words = trimmed.dropFirst(2).split(whereSeparator: \.isWhitespace)
            guard let last = words.last, isPackage(last) else { return nil }
            let name = words.dropLast().joined(separator: " ")
            let package = String(last)
            guard seen.insert(package).inserted else { return nil }
            return AndroidApp(name: name.isEmpty ? AppNames.fallback(package) : name, package: package,
                              isSystem: trimmed.hasPrefix("*"))
        }
        return sorted(apps)
    }

    public static func sorted(_ apps: [AndroidApp]) -> [AndroidApp] {
        apps.sorted { a, b in
            if a.isSystem != b.isSystem { return !a.isSystem }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.package < b.package : order == .orderedAscending
        }
    }

    /// A Java package name: dot-separated identifiers.
    static func isPackage(_ text: Substring) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { part in
            guard let first = part.first, first.isLetter || first == "_" else { return false }
            return part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
        }
    }

    /// Filters for the All Apps window: by name or package, case and diacritics ignored; system
    /// apps only when asked for.
    public static func filter(_ apps: [AndroidApp], query: String, showSystem: Bool) -> [AndroidApp] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return apps.filter { app in
            (showSystem || !app.isSystem)
                && (q.isEmpty || app.name.localizedStandardContains(q) || app.package.localizedStandardContains(q))
        }
    }
}

public enum AppNames {
    /// A display name for a package without asking the Device: the last part of the package,
    /// capitalised (`com.miui.calculator` → "Calculator").
    public static func fallback(_ package: String) -> String {
        let last = package.split(separator: ".").last.map(String.init) ?? package
        return last.prefix(1).uppercased() + last.dropFirst()
    }

    /// The app's name from a cached app list, else a remembered pinned or recent app, else the
    /// fallback. Never runs `--list-apps`.
    public static func name(for package: String, apps: [AndroidApp]?, remembered: [AppRef]) -> String {
        if let app = apps?.first(where: { $0.package == package }) { return app.name }
        if let ref = remembered.first(where: { $0.package == package }) { return ref.name }
        return fallback(package)
    }
}

// MARK: Pinned and recent apps

extension DeviceConfig {
    /// How many recently opened apps are remembered (the menu shows up to 5 that are not pinned).
    public static let recentAppsLimit = 10
    public static let recentAppsShown = 5

    /// Records that an app was opened: it moves to the front of the recent list.
    public mutating func noteOpened(_ app: AppRef) {
        recentApps.removeAll { $0.package == app.package }
        recentApps.insert(app, at: 0)
        if recentApps.count > Self.recentAppsLimit { recentApps.removeLast(recentApps.count - Self.recentAppsLimit) }
        // A pinned app keeps its newest name.
        if let index = pinnedApps.firstIndex(where: { $0.package == app.package }) { pinnedApps[index] = app }
    }

    /// Pins the app, or unpins it when it is pinned.
    public mutating func togglePin(_ app: AppRef) {
        if pinnedApps.contains(where: { $0.package == app.package }) {
            pinnedApps.removeAll { $0.package == app.package }
        } else {
            pinnedApps.append(app)
        }
    }

    /// The recent apps the menu lists: not pinned, at most `recentAppsShown`.
    public var recentAppsToShow: [AppRef] {
        let pinned = Set(pinnedApps.map(\.package))
        return Array(recentApps.filter { !pinned.contains($0.package) }.prefix(Self.recentAppsShown))
    }
}

// MARK: App Windows

/// An App Window's virtual screen and scrcpy command line.
public enum AppWindow {
    /// The virtual screen's density when the config has no `appWindowDPI`.
    public static let defaultDPI = 240

    public struct Size: Sendable, Equatable, Codable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    /// The shape of a Desktop's window; an app's window takes the Device's own screen shape.
    public static let desktopShape = Size(width: 16, height: 10)
    /// The shape of an app's window when the Device does not report its screen size.
    public static let phoneShape = Size(width: 9, height: 20)

    /// 80% of the display's height (as tall as a Mirroring window) in the given shape, at most 90%
    /// of the display's width, in pixels (scrcpy sizes windows in pixels; the virtual screen starts
    /// at the window's size). Both sides are rounded down to a multiple of 8, which video encoders
    /// want.
    public static func size(displayPixelWidth: Int, displayPixelHeight: Int, shape: Size = desktopShape) -> Size? {
        guard displayPixelWidth > 0, displayPixelHeight > 0, shape.width > 0, shape.height > 0 else { return nil }
        let ratio = Double(shape.width) / Double(shape.height)
        var height = Double(displayPixelHeight) * 0.8
        var width = height * ratio
        let maxWidth = Double(displayPixelWidth) * 0.9
        if width > maxWidth {
            width = maxWidth
            height = width / ratio
        }
        func down8(_ v: Double) -> Int { max(8, Int(v) / 8 * 8) }
        return Size(width: down8(width), height: down8(height))
    }

    /// The main display's App Window size for a shape.
    public static func defaultSize(shape: Size = desktopShape) -> Size? {
        let display = CGMainDisplayID()
        let mode = CGDisplayCopyDisplayMode(display)
        let bounds = CGDisplayBounds(display)
        return size(displayPixelWidth: mode?.pixelWidth ?? Int(bounds.width),
                    displayPixelHeight: mode?.pixelHeight ?? Int(bounds.height), shape: shape)
    }

    /// The Device's screen shape from `adb shell wm size` ("Physical size: 1080x2400", with an
    /// "Override size" line after it when one is set, which wins).
    public static func screenShape(wmSize output: String) -> Size? {
        var found: Size?
        for line in output.split(whereSeparator: \.isNewline) where line.contains("size") {
            guard let value = line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) else { continue }
            let sides = value.split(separator: "x").compactMap { Int($0) }
            if sides.count == 2, sides[0] > 0, sides[1] > 0 { found = Size(width: sides[0], height: sides[1]) }
        }
        return found
    }

    /// The window title: "<App> · <Device>", or "Desktop · <Device>" for a Desktop.
    public static func title(appName: String?, deviceName: String) -> String {
        "\(appName ?? "Desktop") · \(deviceName)"
    }

    /// The Device's switches that apply to an App Window. Turn Device Screen Off does not: the
    /// window is on its own virtual screen.
    public struct Switches: Sendable, Equatable {
        public var audio: Bool
        public var alwaysOnTop: Bool
        public var stayAwake: Bool

        public init(audio: Bool = false, alwaysOnTop: Bool = false, stayAwake: Bool = false) {
            self.audio = audio
            self.alwaysOnTop = alwaysOnTop
            self.stayAwake = stayAwake
        }
    }

    /// `--new-display=<W>x<H>/<dpi> [--flex-display] [--window-height=<pixels>] [--start-app=<package>]
    /// [--no-audio] [--always-on-top] [--stay-awake] --window-title=<App> · <Device>
    /// --serial=<adb serial>`. No package opens a Desktop.
    ///
    /// `flexible` makes the virtual screen follow the window as it is resized. Without it the
    /// screen keeps its size and the window scales the picture, opening `windowHeight` tall
    /// (scrcpy refuses a window size together with `--flex-display`).
    public static func arguments(package: String?, title: String, adbSerial: String, size: Size?, dpi: Int,
                                 switches: Switches = Switches(), flexible: Bool = true, windowHeight: Int? = nil) -> [String] {
        let display = size.map { "--new-display=\($0.width)x\($0.height)/\(dpi)" } ?? "--new-display=/\(dpi)"
        var args = [display]
        if flexible {
            args.append("--flex-display")
        } else if let windowHeight {
            args.append("--window-height=\(windowHeight)")
        }
        if let package { args.append("--start-app=\(package)") }
        if !switches.audio { args.append("--no-audio") }
        if switches.alwaysOnTop { args.append("--always-on-top") }
        if switches.stayAwake { args.append("--stay-awake") }
        args += ["--window-title=\(title)", "--serial=\(adbSerial)"]
        return args
    }

    /// The Device's screen density from `adb shell wm density` ("Physical density: 440", with an
    /// "Override density" line after it when one is set, which wins).
    public static func screenDensity(wmDensity output: String) -> Int? {
        var found: Int?
        for line in output.split(whereSeparator: \.isNewline) where line.contains("density") {
            if let value = line.split(separator: ":").last.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), value > 0 {
                found = value
            }
        }
        return found
    }
}

// MARK: Keyboard and mouse only

public enum OtgMode {
    /// `scrcpy --otg --serial=<usb serial>`: the Mac's keyboard and mouse act as if plugged into
    /// the Device. Works over USB only, and needs no Mirroring.
    public static func arguments(usbSerial: String, title: String) -> [String] {
        ["--otg", "--window-title=\(title)", "--serial=\(usbSerial)"]
    }
}

extension AppWindow {
    public static func preferenceKey(_ id: DeviceID, _ package: String) -> String { "appWindowFrame|" + id + "|" + package }

    public static func placement(_ id: DeviceID, package: String?) -> [String] {
        guard let package, let frame = UserDefaults.standard.array(forKey: preferenceKey(id, package)) as? [Int],
              frame.count == 4, frame[2] > 0, frame[3] > 0 else { return [] }
        var count: UInt32 = 0
        CGGetDisplaysWithPoint(CGPoint(x: frame[0] + 10, y: frame[1] + 10), 0, nil, &count)
        guard count > 0 else { return [] }
        return ["--window-x=\(frame[0])", "--window-y=\(frame[1])", "--window-width=\(frame[2])", "--window-height=\(frame[3])"]
    }
}

public struct MutedApps {
    public private(set) var packages: Set<String>
    public init(_ names: [String]) { packages = Set(names) }

    public mutating func toggle(_ package: String) {
        if packages.remove(package) == nil { packages.insert(package) }
    }
}
