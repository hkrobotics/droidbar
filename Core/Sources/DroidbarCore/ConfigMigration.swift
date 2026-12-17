import Foundation

/// The one-time move from the stage 1–3 config format to Profiles by purpose (`configVersion` 2).
extension Config {
    /// The default Profiles of versions up to 0.1.3, as they were written to config files.
    public static let legacyDefaultProfiles: [Profile] = {
        let balanced = ["--max-size=1080", "--max-fps=60", "--video-bit-rate=8M"]
        return [
            Profile(name: "Balanced", options: balanced),
            Profile(name: "Sharp", options: ["--max-fps=60", "--video-bit-rate=16M"]),
            Profile(name: "Light", options: ["--max-size=720", "--max-fps=30", "--video-bit-rate=2M"]),
            Profile(name: "TV", options: ["--max-size=480", "--max-fps=15", "--video-bit-rate=2M", "--keyboard=uhid"]),
            Profile(name: "Screen off", options: balanced + ["--turn-screen-off", "--stay-awake"]),
            Profile(name: "Record", options: balanced + ["--record={recordings}/{name}-{timestamp}.mp4"]),
        ]
    }()

    /// What each old default Profile became; nil means it is gone (Record is a menu action now).
    static let legacyRenames: [String: String?] = [
        "Balanced": Profile.everydayName,
        "Sharp": "Crisp",
        "Light": "Weak Wi-Fi",
        "TV": Profile.tvName,
        "Screen off": "Desk",
        "Record": nil,
    ]

    /// True when the file predates `configVersion` 2 and `migrated()` would change it.
    public var needsMigration: Bool { (configVersion ?? 1) < Config.currentVersion }

    /// Moves an old config to the current format, once:
    /// - Profiles whose name and options still equal an old default are replaced by the new
    ///   default set (Balanced→Everyday, Sharp→Crisp, Light→Weak Wi-Fi, Screen off→Desk, Record
    ///   removed). Edited and user-made Profiles are kept, after the new defaults; a new default
    ///   whose name a kept Profile already has is left out.
    /// - A Device's default Profile follows the rename when its Profile was replaced.
    /// - Per-Device overrides equal to the old defaults (audio off, always on top on, screen off
    ///   off, stay awake off) become unset, so the Profile decides.
    /// - `configVersion` becomes 2.
    /// A config already at version 2 is returned unchanged.
    public func migrated() -> Config {
        guard needsMigration else { return self }
        var config = self

        let untouched = Set(profiles.filter { Config.legacyDefaultProfiles.contains($0) }.map(\.name))
        let kept = profiles.filter { !untouched.contains($0.name) }
        let keptNames = Set(kept.map(\.name))
        config.profiles = Profile.defaults.filter { !keptNames.contains($0.name) } + kept

        for index in config.devices.indices {
            var device = config.devices[index]
            if let name = device.profile, untouched.contains(name), let renamed = Config.legacyRenames[name] {
                device.profile = renamed
            }
            var o = device.overrides
            if o.audio == false { o.audio = nil }
            if o.alwaysOnTop == true { o.alwaysOnTop = nil }
            if o.screenOff == false { o.screenOff = nil }
            if o.stayAwake == false { o.stayAwake = nil }
            device.overrides = o
            config.devices[index] = device
        }
        config.configVersion = Config.currentVersion
        return config
    }
}
