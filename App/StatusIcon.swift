import AppKit

/// The menu-bar icon: outlined when no Device is Connected, filled when one is, with a small dot
/// while anything is Mirroring. Always a template image.
enum StatusIcon {
    static func image(connected: Bool, mirroring: Bool) -> NSImage {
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

    /// Shown briefly after a Custom Command succeeds.
    static func success() -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Droidbar, command succeeded")?
            .withSymbolConfiguration(configuration) ?? NSImage()
        image.isTemplate = true
        return image
    }
}
