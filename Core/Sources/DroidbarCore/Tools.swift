import Foundation

/// An external tool droidbar runs but never bundles (ADR 2).
public enum Tool: String, Codable, Sendable, CaseIterable {
    case adb
    case scrcpy
    case emulator

    /// One line telling the user how to get the tool.
    public var installHint: String {
        switch self {
        case .adb: "adb not found. Install Android platform-tools: brew install --cask android-platform-tools"
        case .scrcpy: "scrcpy not found. Install it: brew install scrcpy"
        case .emulator: "Android emulator not found. Install it with Android Studio's SDK Manager"
        }
    }

    /// Where the tool lives inside an Android SDK, if it comes from one.
    var sdkSubpath: String? {
        switch self {
        case .adb: "platform-tools/adb"
        case .emulator: "emulator/emulator"
        case .scrcpy: nil
        }
    }
}

/// Absolute paths of the tools that were found. A nil path disables that tool's features.
public struct ResolvedTools: Sendable, Equatable, Codable {
    public var adb: String?
    public var scrcpy: String?
    public var emulator: String?

    public init(adb: String? = nil, scrcpy: String? = nil, emulator: String? = nil) {
        self.adb = adb
        self.scrcpy = scrcpy
        self.emulator = emulator
    }

    public subscript(tool: Tool) -> String? {
        switch tool {
        case .adb: adb
        case .scrcpy: scrcpy
        case .emulator: emulator
        }
    }

    public func url(_ tool: Tool) -> URL? { self[tool].map { URL(fileURLWithPath: $0) } }
}

/// Finds tools by absolute path. A GUI app does not inherit the shell PATH, so every
/// well-known location is checked explicitly.
///
/// Order: config override, then the Android SDK (`$ANDROID_HOME`, `$ANDROID_SDK_ROOT`,
/// `~/Library/Android/sdk`) for adb and emulator, then `/opt/homebrew/bin`, `/usr/local/bin`,
/// then each `PATH` entry.
public struct ToolResolver: Sendable {
    public var environment: [String: String]
    public var homeDirectory: String
    public var isExecutable: @Sendable (String) -> Bool

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory(),
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) {
        self.environment = environment
        self.homeDirectory = homeDirectory
        self.isExecutable = isExecutable
    }

    public func candidates(for tool: Tool, override: String?) -> [String] {
        var paths: [String] = []
        if let override, !override.isEmpty { paths.append(expandTilde(override, home: homeDirectory)) }
        if let sub = tool.sdkSubpath {
            for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
                if let root = environment[key], !root.isEmpty { paths.append(root + "/" + sub) }
            }
            paths.append(homeDirectory + "/Library/Android/sdk/" + sub)
        }
        paths.append("/opt/homebrew/bin/" + tool.rawValue)
        paths.append("/usr/local/bin/" + tool.rawValue)
        for dir in (environment["PATH"] ?? "").split(separator: ":") where !dir.isEmpty {
            paths.append(dir + "/" + tool.rawValue)
        }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    public func resolve(_ tool: Tool, override: String?) -> String? {
        candidates(for: tool, override: override).first(where: isExecutable)
    }

    public func resolveAll(_ overrides: ToolPaths) -> ResolvedTools {
        ResolvedTools(
            adb: resolve(.adb, override: overrides.adb),
            scrcpy: resolve(.scrcpy, override: overrides.scrcpy),
            emulator: resolve(.emulator, override: overrides.emulator)
        )
    }
}

/// Replaces a leading `~` with the home directory.
public func expandTilde(_ path: String, home: String = NSHomeDirectory()) -> String {
    if path == "~" { return home }
    if path.hasPrefix("~/") { return home + path.dropFirst() }
    return path
}
