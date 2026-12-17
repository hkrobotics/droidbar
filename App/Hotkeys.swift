import KeyboardShortcuts
import os

/// Global hotkeys. KeyboardShortcuts keeps the chosen shortcuts in macOS preferences
/// (`UserDefaults`), not in the config file: they belong to this Mac (ADR 1).
extension KeyboardShortcuts.Name {
    /// Opens the status item's menu. ⌥⇧E unless the user changes it.
    static let quickOpen = Self("quickOpen", initial: .init(.o, modifiers: [.option, .shift]))
    static let openMenu = Self("openMenu", initial: .init(.e, modifiers: [.option, .shift]))
    /// Mirrors the most recently used Device. Unset by default.
    static let mirrorMostRecent = Self("mirrorMostRecentlyUsedDevice")
}

enum Hotkeys {
    static func register(quickOpen: @escaping () -> Void, openMenu: @escaping () -> Void, mirrorMostRecent: @escaping () -> Void) {
        KeyboardShortcuts.onKeyUp(for: .quickOpen, action: quickOpen)
        KeyboardShortcuts.onKeyUp(for: .openMenu, action: openMenu)
        KeyboardShortcuts.onKeyUp(for: .mirrorMostRecent, action: mirrorMostRecent)
        let open = KeyboardShortcuts.getShortcut(for: .openMenu).map { "\($0)" } ?? "none"
        let mirror = KeyboardShortcuts.getShortcut(for: .mirrorMostRecent).map { "\($0)" } ?? "none"
        Logger.app.info("hotkeys registered: open menu \(open, privacy: .public), mirror most recent \(mirror, privacy: .public)")
    }
}
