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
        if item.title != model.title { item.title = model.title }
        if #available(macOS 14.4, *) {
            if item.subtitle != model.subtitle { item.subtitle = model.subtitle }
        }
        item.badge = model.detail.map { NSMenuItemBadge(string: $0) }
        item.image = model.icon.flatMap(Self.image)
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

    // MARK: Icons

    private static var images: [MenuIcon: NSImage] = [:]

    /// The SF Symbol for an icon, tinted, and cached: the same few icons are asked for on every refresh.
    private static func image(_ icon: MenuIcon) -> NSImage? {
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
