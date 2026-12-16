import AppKit
import DroidbarCore

/// Accepts `.apk` files dropped on the status item. The status bar button's window forwards
/// dragging messages to its delegate, so no view subclass is needed.
final class StatusDropTarget: NSObject, NSWindowDelegate, NSDraggingDestination {
    private let onDrop: ([String]) -> Void
    private weak var window: NSWindow?

    init(onDrop: @escaping ([String]) -> Void) {
        self.onDrop = onDrop
    }

    /// Registers on the button's window. Called again after each Snapshot, so a status bar
    /// window AppKit replaced (screen changes) is picked up too.
    func attach(to button: NSStatusBarButton?) {
        guard let window = button?.window, window !== self.window || window.delegate !== self else { return }
        window.registerForDraggedTypes([.fileURL])
        window.delegate = self
        self.window = window
    }

    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        apks(in: sender).isEmpty ? [] : .copy
    }

    func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        apks(in: sender).isEmpty ? [] : .copy
    }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let apks = apks(in: sender)
        guard !apks.isEmpty else { return false }
        onDrop(apks)
        return true
    }

    private func apks(in info: any NSDraggingInfo) -> [String] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return ApkInstall.apks(urls.map(\.path))
    }
}
