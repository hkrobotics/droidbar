import AppKit
import DroidbarCore
import SwiftUI

/// A borderless window that can take the keyboard, so Escape and ⌘ shortcuts reach it.
private final class PanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The status item's panel: the menu's entries drawn the way the system's own menu-bar panels
/// are (Wi-Fi, Sound), with a page per Device instead of nested submenus.
///
/// It renders the same `MenuEntry` values `MenuBuilder` makes, so what the panel offers is decided
/// and tested in the core; this decides only how it looks and moves.
final class StatusPanel {
    var onOpen: (() -> Void)?
    var onAction: ((MenuAction) -> Void)?

    private let model = PanelModel()
    private var window: PanelWindow?
    private weak var button: NSStatusBarButton?
    private var monitors: [Any] = []
    private var spaceObserver: NSObjectProtocol?

    var isOpen: Bool { window?.isVisible == true }

    func apply(_ entries: [MenuEntry]) {
        guard entries != model.entries else { return }
        model.entries = entries
        model.clampPath()
    }

    func toggle(from button: NSStatusBarButton) {
        if isOpen { close() } else { open(from: button) }
    }

    // MARK: Opening and closing

    private func open(from button: NSStatusBarButton) {
        self.button = button
        onOpen?()
        model.path = []
        let window = window ?? makeWindow(on: button.window?.screen)
        self.window = window
        place(window, size: window.frame.size)
        button.highlight(true)
        window.makeKeyAndOrderFront(nil)
        watchForDismissal()
    }

    func close() {
        guard isOpen else { return }
        window?.orderOut(nil)
        button?.highlight(false)
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
    }

    private func makeWindow(on screen: NSScreen?) -> PanelWindow {
        let window = PanelWindow(contentRect: NSRect(x: 0, y: 0, width: PanelMetrics.width, height: 200),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isFloatingPanel = true
        window.level = .popUpMenu
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.animationBehavior = .utilityWindow

        // Room for the menu bar above and a margin below; taller content scrolls.
        let available = (screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let root = PanelRootView(model: model, maxRowsHeight: max(240, available - 90)) { [weak self] item in
            self?.perform(item)
        }
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak self] size in
            guard let self, let window = self.window else { return }
            place(window, size: size)
        }
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        window.contentView = Self.backdrop(around: hosting)
        return window
    }

    /// The system's glass where there is one (macOS 26 and later), the menu material before.
    private static func backdrop(around content: NSView) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = PanelMetrics.cornerRadius
            glass.contentView = content
            return glass
        }
        let effect = NSVisualEffectView()
        effect.material = .menu
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = PanelMetrics.cornerRadius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }

    /// Under the status item, its top edge fixed while the height follows the page, kept on screen.
    private func place(_ window: NSWindow, size: CGSize) {
        guard size.width > 0, size.height > 0, let buttonWindow = button?.window else { return }
        let anchor = buttonWindow.frame
        let screen = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        var x = anchor.midX - size.width / 2
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        let top = anchor.minY - 6
        let frame = NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        if window.frame != frame { window.setFrame(frame, display: true) }
    }

    /// Closes on a click anywhere else, on Escape at the root, and when the Space changes.
    private func watchForDismissal() {
        guard monitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in self?.close() }) {
            monitors.append(outside)
        }
        if let inside = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            guard let self else { return event }
            // The status item's own click toggles; a click in another Droidbar window dismisses.
            if event.window !== window, event.window !== button?.window { close() }
            return event
        }) {
            monitors.append(inside)
        }
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self, event.window === window else { return event }
            return handle(key: event) ? nil : event
        }) {
            monitors.append(keys)
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    /// Escape and ← go back a page (Escape closes at the root); ⌘ with a root row's key runs it.
    private func handle(key event: NSEvent) -> Bool {
        let escape: UInt16 = 53, left: UInt16 = 123
        if event.keyCode == escape || event.keyCode == left {
            if model.path.isEmpty {
                guard event.keyCode == escape else { return false }
                close()
            } else {
                withAnimation(.snappy(duration: 0.2)) { model.back() }
            }
            return true
        }
        guard event.modifierFlags.contains(.command), let typed = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }
        for case let .item(item) in model.entries where !item.keyEquivalent.isEmpty && item.keyEquivalent == typed && item.enabled {
            perform(item)
            return true
        }
        return false
    }

    private func perform(_ item: MenuItemModel) {
        guard item.enabled, let action = item.action else { return }
        // Dialogs and windows the action opens must not appear under the panel.
        if !action.keepsPanelOpen { close() }
        onAction?(action)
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
