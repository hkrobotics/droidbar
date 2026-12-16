import AppKit
import os

/// The menu-bar icon: outlined when no Device is Connected, filled when one is, with a small dot
/// while anything is Mirroring. Always a template image.
///
/// The three states come from the asset catalog (`MenuBarIdle`, `MenuBarConnected`,
/// `MenuBarMirroring`); if one fails to load, the SF Symbol drawing below stands in.
enum StatusIcon {
    enum State: String {
        case idle = "MenuBarIdle"
        case connected = "MenuBarConnected"
        case mirroring = "MenuBarMirroring"
    }

    static func image(connected: Bool, mirroring: Bool) -> NSImage {
        let state: State = mirroring ? .mirroring : connected ? .connected : .idle
        if let image = asset(state) { return image }
        return symbolImage(connected: connected, mirroring: mirroring)
    }

    /// Logs once at launch which states load from the asset catalog.
    static func logAssetStatus() {
        let loaded = [State.idle, .connected, .mirroring].map { "\($0.rawValue)=\(asset($0) != nil)" }
        Logger.app.info("menu-bar icons from asset catalog: \(loaded.joined(separator: " "), privacy: .public)")
    }

    private static func asset(_ state: State) -> NSImage? {
        guard let image = NSImage(named: state.rawValue)?.copy() as? NSImage else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        image.accessibilityDescription = state == .mirroring ? "Droidbar, Mirroring" : "Droidbar"
        return image
    }

    private static func symbolImage(connected: Bool, mirroring: Bool) -> NSImage {
        let name = connected ? "iphone.circle.fill" : "iphone.circle"
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: "Droidbar")?
            .withSymbolConfiguration(configuration) ?? NSImage()
        guard mirroring else {
            symbol.isTemplate = true
            return symbol
        }
        let dot: CGFloat = 5
        let size = NSSize(width: symbol.size.width + dot - 1, height: max(symbol.size.height, 16))
        let image = NSImage(size: size, flipped: false) { _ in
            symbol.draw(in: NSRect(x: 0, y: (size.height - symbol.size.height) / 2,
                                   width: symbol.size.width, height: symbol.size.height))
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: size.width - dot, y: 0, width: dot, height: dot)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Droidbar, Mirroring"
        return image
    }

    /// Shown briefly after an action succeeds (Custom Command, screenshot, APK install).
    static func success() -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Droidbar, succeeded")?
            .withSymbolConfiguration(configuration) ?? NSImage()
        image.isTemplate = true
        return image
    }
}
