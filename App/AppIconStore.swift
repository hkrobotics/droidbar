import AppKit
import DroidbarCore

/// Android app icons read from Devices, as images. The files are written by the manager
/// (`loadAppIcons`); this reads and keeps them.
enum AppIconStore {
    static let cache = AppIconCache.standard
    static let helper = Bundle.main.url(forResource: "droidbar-icons", withExtension: "dex")

    private static var images: [String: NSImage] = [:]

    /// The app's icon at `side` points with rounded corners, or nil when it has not been read.
    static func image(device: DeviceID, package: String, side: CGFloat) -> NSImage? {
        let key = "\(device)\n\(package)\n\(side)"
        if let image = images[key] { return image }
        guard let cache, cache.has(device: device, package: package),
              let source = NSImage(contentsOf: cache.url(device: device, package: package))
        else { return nil }
        // Icons the Device does not shape itself come square; every icon gets the same corners.
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: side * 0.22, yRadius: side * 0.22).addClip()
            source.draw(in: rect)
            return true
        }
        images[key] = image
        return image
    }

    /// Forgets the images of a Device, after its icons were read again.
    static func forget(device: DeviceID) {
        images = images.filter { !$0.key.hasPrefix("\(device)\n") }
    }
}
