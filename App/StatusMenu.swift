import AppKit
import DroidbarCore

/// Holds a `MenuAction` on an `NSMenuItem`.
private final class ActionBox: NSObject {
    let action: MenuAction
    init(_ action: MenuAction) { self.action = action }
}

/// The status item's menu. Renders `MenuEntry` values and, when only titles, states or checkmarks
/// changed, updates the existing items in place so open submenus stay open.
final class StatusMenu: NSMenu, NSMenuDelegate {
    var onOpen: (() -> Void)?
    var onAction: ((MenuAction) -> Void)?
    private var current: [MenuEntry] = []

    // NSMenu's initializers are nonisolated; menus are only ever made on the main thread.
    nonisolated convenience init() {
        self.init(title: "Droidbar")
    }

    nonisolated override init(title: String) {
        super.init(title: title)
        MainActor.assumeIsolated {
            autoenablesItems = false
            delegate = self
            minimumWidth = Self.width
        }
    }

    @available(*, unavailable)
    nonisolated required init(coder: NSCoder) { fatalError("not used") }

    func menuWillOpen(_ menu: NSMenu) {
        onOpen?()
    }

    func apply(_ entries: [MenuEntry]) {
        guard entries != current else { return }
        if MenuEntry.sameShape(entries, current) {
            update(self, with: entries)
        } else {
            rebuild(self, with: entries)
        }
        current = entries
    }

    // MARK: Rendering

    private func rebuild(_ menu: NSMenu, with entries: [MenuEntry]) {
        menu.removeAllItems()
        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case let .header(title):
                menu.addItem(.sectionHeader(title: title))
            case let .item(model):
                let item = NSMenuItem()
                configure(item, with: model)
                if let children = model.children {
                    let submenu = NSMenu(title: model.title)
                    submenu.autoenablesItems = false
                    rebuild(submenu, with: children)
                    item.submenu = submenu
                }
                menu.addItem(item)
            }
        }
    }

    private func update(_ menu: NSMenu, with entries: [MenuEntry]) {
        for (item, entry) in zip(menu.items, entries) {
            switch entry {
            case .separator:
                continue
            case let .header(title):
                if item.title != title { item.title = title }
            case let .item(model):
                configure(item, with: model)
                if let children = model.children, let submenu = item.submenu {
                    submenu.title = model.title
                    update(submenu, with: children)
                }
            }
        }
    }

    private func configure(_ item: NSMenuItem, with model: MenuItemModel) {
        let title = Self.clipped(model.title, to: 44)
        let subtitle = model.subtitle.map { Self.clipped($0, to: 52) }
        if item.title != title { item.title = title }
        if #available(macOS 14.4, *) {
            if item.subtitle != subtitle { item.subtitle = subtitle }
        }
        let wasClipped = title != model.title || subtitle != model.subtitle
        item.toolTip = wasClipped ? [model.title, model.subtitle].compactMap { $0 }.joined(separator: "\n") : nil
        // A long message would stretch the whole menu, so it wraps inside the menu's width instead.
        let wraps = !model.enabled && model.action == nil && model.children == nil
            && model.subtitle == nil && model.title.count > 44
        if wraps {
            if (item.view as? WrappedNote)?.text != model.title { item.view = WrappedNote(model.title, width: Self.width) }
        } else if item.view != nil {
            item.view = nil
        }
        item.badge = model.detail.map { NSMenuItemBadge(string: $0) }
        item.image = model.icon.flatMap(Self.image)
        // macOS 27 hides menu item images unless the item asks for them.
        if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }
        item.state = model.checked ? .on : .off
        item.isEnabled = model.enabled
        if item.keyEquivalent != model.keyEquivalent { item.keyEquivalent = model.keyEquivalent }
        if let action = model.action {
            item.target = self
            item.action = #selector(itemChosen(_:))
            item.representedObject = ActionBox(action)
        } else {
            item.target = nil
            item.action = model.children == nil ? nil : item.action
            item.representedObject = nil
        }
    }

    @objc private func itemChosen(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? ActionBox else { return }
        onAction?(box.action)
    }

    // MARK: Width

    /// The menu's width. Rows are clipped or wrapped to fit, so the menu does not change size
    /// with what it happens to be showing.
    private static let width: CGFloat = 340

    private static func clipped(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = (limit - 1) * 2 / 3
        return text.prefix(head) + "…" + text.suffix(limit - 1 - head)
    }

    // MARK: Icons

    private static var images: [MenuIcon: NSImage] = [:]

    /// The SF Symbol for an icon, tinted, and cached: the same few icons are asked for on every refresh.
    private static func image(_ icon: MenuIcon) -> NSImage? {
        // An app's own icon once it has been read from the Device; its symbol until then.
        if let app = icon.app, let image = AppIconStore.image(device: app.device, package: app.package, side: 18) {
            return image
        }
        var icon = icon
        icon.app = nil
        if let cached = images[icon] { return cached }
        // "smartphone" is the platform-neutral phone; older systems only have "iphone".
        let names = icon.symbol == "smartphone" ? ["smartphone", "iphone"] : [icon.symbol]
        guard let symbol = names.lazy.compactMap({ NSImage(systemSymbolName: $0, accessibilityDescription: nil) }).first
        else { return nil }
        var configuration = NSImage.SymbolConfiguration(pointSize: icon.large ? 20 : 14, weight: .regular)
        let color: NSColor? = switch icon.tint {
        case .plain: nil
        case .dim: .tertiaryLabelColor
        case .green: .systemGreen
        case .blue: .systemBlue
        case .red: .systemRed
        case .orange: .systemOrange
        }
        if let color { configuration = configuration.applying(.init(paletteColors: [color])) }
        let image = symbol.withSymbolConfiguration(configuration) ?? symbol
        // An untinted symbol stays a template, so it follows the menu's text colour and highlight.
        image.isTemplate = color == nil
        images[icon] = image
        return image
    }
}

/// A message row that wraps over several lines at the menu's width.
private final class WrappedNote: NSView {
    let text: String

    init(_ text: String, width: CGFloat) {
        self.text = text
        let inset: CGFloat = 14
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.isSelectable = false
        label.preferredMaxLayoutWidth = width - inset * 2
        let height = ceil(label.sizeThatFits(NSSize(width: width - inset * 2, height: .greatestFiniteMagnitude)).height)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height + 8))
        label.frame = NSRect(x: inset, y: 4, width: width - inset * 2, height: height)
        label.autoresizingMask = [.width]
        autoresizingMask = [.width]
        addSubview(label)
        setAccessibilityLabel(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}
