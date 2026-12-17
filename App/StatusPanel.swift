import AppKit
import DroidbarCore
import SwiftUI

/// The status item's panel: the menu's entries drawn the way the system's own menu-bar panels
/// are (Wi-Fi, Sound), with a page per Device instead of nested submenus.
///
/// It is an ordinary `NSMenu` holding one item whose view is the page. The system therefore owns
/// everything a menu does: the glass and its edges, where it opens, the status item's highlight,
/// closing on a second click, a click elsewhere or Escape. This draws only the page.
///
/// It renders the same `MenuEntry` values `MenuBuilder` makes, so what the panel offers is decided
/// and tested in the core.
final class StatusPanel: NSObject, NSMenuDelegate {
    var onOpen: (() -> Void)?
    var onAction: ((MenuAction) -> Void)?

    /// Set as the status item's menu.
    let menu = NSMenu()

    private let model = PanelModel()
    private var hosting: NSView?
    /// The row chosen, run once the menu has closed so its dialogs never open under it.
    private var pending: MenuAction?

    override init() {
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false

        // Room for the menu bar above and a margin below; taller content scrolls.
        let available = NSScreen.main?.visibleFrame.height ?? 800
        let root = PanelRootView(model: model, maxRowsHeight: max(240, available - 90)) { [weak self] item in
            self?.perform(item)
        }
        // Measured before it is stretched: the item's view follows the page's own size.
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak self] size in
            // Before the rows are measured there is only the header: not a size worth showing.
            guard size.height > 60 else { return }
            // On the next turn of the run loop, not inside the layout pass that reported it.
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated { self?.hosting?.setFrameSize(size) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.frame = NSRect(x: 0, y: 0, width: PanelMetrics.width, height: 300)
        self.hosting = hosting
        let page = NSMenuItem()
        page.view = hosting
        menu.addItem(page)
    }

    func apply(_ entries: [MenuEntry]) {
        guard entries != model.entries else { return }
        model.entries = entries
        model.clampPath()
        // Hidden items carry the first page's keyboard shortcuts while the menu is open.
        while menu.items.count > 1 { menu.removeItem(at: 1) }
        for case let .item(item) in entries where !item.keyEquivalent.isEmpty && item.enabled && item.action != nil {
            let shortcut = NSMenuItem(title: item.title, action: #selector(runShortcut(_:)), keyEquivalent: item.keyEquivalent)
            shortcut.target = self
            shortcut.representedObject = item.title
            shortcut.isHidden = true
            shortcut.allowsKeyEquivalentWhenHidden = true
            menu.addItem(shortcut)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        onOpen?()
        model.path = []
    }

    func menuDidClose(_ menu: NSMenu) {
        guard let action = pending else { return }
        pending = nil
        DispatchQueue.main.async { [weak self] in self?.onAction?(action) }
    }

    @objc private func runShortcut(_ sender: NSMenuItem) {
        guard let title = sender.representedObject as? String else { return }
        for case let .item(item) in model.entries where item.title == title && item.enabled {
            if let action = item.action { onAction?(action) }
            return
        }
    }

    private func perform(_ item: MenuItemModel) {
        guard item.enabled, let action = item.action else { return }
        if action.keepsPanelOpen {
            onAction?(action)
        } else {
            pending = action
            menu.cancelTracking()
        }
    }
}

// MARK: Checking the live panel

extension StatusPanel {
    /// Opens a page of the open panel, as clicking its rows would (`--open-panel`).
    func debugOpen(path: [Int]) {
        model.path = path
        model.clampPath()
    }

    /// The open panel's page as it is laid out now, as a PNG, with its own frame and the frame of
    /// the menu's window around it. The glass does not draw this way; the page does.
    func debugPNG() -> (Data, NSRect, NSRect)? {
        guard let view = hosting, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:]).map { ($0, view.frame, view.window?.frame ?? .zero) }
    }
}

// MARK: Rendering to an image

extension StatusPanel {
    /// Draws a page of the panel into a PNG, without showing it: for checking the design from the
    /// command line (`--run-action render-panel`). The glass is replaced by a flat background.
    static func renderPNG(entries: [MenuEntry], path: [Int], dark: Bool) -> Data? {
        _ = NSApplication.shared
        let model = PanelModel()
        model.entries = entries
        model.path = path
        model.clampPath()
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let root = PanelRootView(model: model, maxRowsHeight: nil) { _ in }
            .background(Color(nsColor: dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)))
            .clipShape(RoundedRectangle(cornerRadius: PanelMetrics.cornerRadius, style: .continuous))
            .padding(12)
            .background(Color(nsColor: dark ? NSColor(white: 0.05, alpha: 1) : NSColor(white: 0.75, alpha: 1)))
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = appearance
        let size = hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}
