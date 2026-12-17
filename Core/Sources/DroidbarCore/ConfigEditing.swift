import Foundation

/// Why a Settings edit was refused.
public enum ConfigEditError: Error, Sendable, Equatable, CustomStringConvertible {
    case emptyName
    case duplicateProfile(String)
    case noSuchProfile(String)
    case noOptions
    case invalidPort(String)
    case noSuchCommand
    case emptyCommand
    /// The file has a problem (or could not be written); nothing was saved.
    case notSaved(String)
    case readOnly

    public var description: String {
        switch self {
        case .emptyName: "The name cannot be empty."
        case let .duplicateProfile(name): "A Profile named “\(name)” already exists."
        case let .noSuchProfile(name): "There is no Profile named “\(name)”."
        case .noOptions: "A Profile needs at least one option."
        case let .invalidPort(text): "“\(text)” is not a port number."
        case .noSuchCommand: "That Custom Command no longer exists."
        case .emptyCommand: "The command cannot be empty."
        case let .notSaved(reason): reason
        case .readOnly: "Settings cannot be changed in this mode."
        }
    }
}

// MARK: Profiles

extension Profile {
    /// Options as the Settings window shows them: one option per line.
    public static func optionsText(_ options: [String]) -> String {
        options.joined(separator: "\n")
    }

    /// Reads options typed one per line. Blank lines and surrounding spaces are dropped; a line is
    /// kept whole, so a value may contain spaces (`--window-title=My Phone`).
    public static func parseOptions(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

extension Config {
    static func cleanName(_ name: String) throws(ConfigEditError) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .emptyName }
        return trimmed
    }

    /// Adds a Profile at the end.
    public mutating func addProfile(name: String, options: [String]) throws(ConfigEditError) {
        let name = try Self.cleanName(name)
        guard profile(named: name) == nil else { throw .duplicateProfile(name) }
        guard !options.isEmpty else { throw .noOptions }
        profiles.append(Profile(name: name, options: options))
    }

    /// Renames a Profile and every Device that uses it as its default.
    public mutating func renameProfile(_ old: String, to new: String) throws(ConfigEditError) {
        let new = try Self.cleanName(new)
        guard let index = profiles.firstIndex(where: { $0.name == old }) else { throw .noSuchProfile(old) }
        guard new != old else { return }
        guard profile(named: new) == nil else { throw .duplicateProfile(new) }
        profiles[index].name = new
        for i in devices.indices where devices[i].profile == old { devices[i].profile = new }
    }

    public mutating func setProfileOptions(_ name: String, _ options: [String]) throws(ConfigEditError) {
        guard let index = profiles.firstIndex(where: { $0.name == name }) else { throw .noSuchProfile(name) }
        guard !options.isEmpty else { throw .noOptions }
        profiles[index].options = options
    }

    /// Saves the Settings editor's changes to a Profile: options, description and icon, then the
    /// name (Devices that use it follow). A blank description or icon is removed.
    public mutating func updateProfile(_ name: String, newName: String, options: [String], description: String?,
                                       icon: String?) throws(ConfigEditError) {
        try setProfileOptions(name, options)
        guard let index = profiles.firstIndex(where: { $0.name == name }) else { throw .noSuchProfile(name) }
        func clean(_ text: String?) -> String? {
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        profiles[index].description = clean(description)
        profiles[index].icon = clean(icon)
        try renameProfile(name, to: newName)
    }

    /// Deletes a Profile. Devices that used it fall back to their Kind's default (Everyday for a
    /// Phone, TV for a TV).
    public mutating func deleteProfile(_ name: String) throws(ConfigEditError) {
        guard profiles.contains(where: { $0.name == name }) else { throw .noSuchProfile(name) }
        profiles.removeAll { $0.name == name }
        for i in devices.indices where devices[i].profile == name { devices[i].profile = nil }
    }

    // MARK: Tools

    /// Sets a tool path override; an empty or blank path removes it.
    public mutating func setToolOverride(_ tool: Tool, _ path: String?) {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        tools[tool] = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    // MARK: Custom Commands

    public mutating func addCustomCommand(_ command: CustomCommand) throws(ConfigEditError) {
        customCommands.append(try Self.validated(command))
    }

    public mutating func updateCustomCommand(at index: Int, _ command: CustomCommand) throws(ConfigEditError) {
        guard customCommands.indices.contains(index) else { throw .noSuchCommand }
        customCommands[index] = try Self.validated(command)
    }

    public mutating func deleteCustomCommand(at index: Int) throws(ConfigEditError) {
        guard customCommands.indices.contains(index) else { throw .noSuchCommand }
        customCommands.remove(at: index)
    }

    static func validated(_ command: CustomCommand) throws(ConfigEditError) -> CustomCommand {
        var command = command
        command.name = try cleanName(command.name)
        command.command = command.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.command.isEmpty else { throw .emptyCommand }
        return command
    }

    // MARK: Devices

    /// The Known Device used most recently (for the "mirror most recently used Device" hotkey).
    public var mostRecentlyUsedDevice: DeviceConfig? {
        devices.filter { $0.lastUsed != nil }.max { $0.lastUsed! < $1.lastUsed! }
    }
}

extension ToolPaths {
    public subscript(tool: Tool) -> String? {
        get {
            switch tool {
            case .adb: adb
            case .scrcpy: scrcpy
            case .emulator: emulator
            }
        }
        set {
            switch tool {
            case .adb: adb = newValue
            case .scrcpy: scrcpy = newValue
            case .emulator: emulator = newValue
            }
        }
    }
}

extension CommandTarget {
    public var label: String {
        switch self {
        case .devices: "Devices"
        case .emulators: "Emulators"
        case .simulators: "Simulators"
        case .all: "All"
        }
    }
}
