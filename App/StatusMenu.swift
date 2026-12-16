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
        let tab = tabLocation(for: entries)
        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case let .item(model):
                let item = NSMenuItem()
                configure(item, with: model, tab: tab)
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
        let tab = tabLocation(for: entries)
        for (item, entry) in zip(menu.items, entries) {
            guard case let .item(model) = entry else { continue }
            configure(item, with: model, tab: tab)
            if let children = model.children, let submenu = item.submenu {
                submenu.title = model.title
                update(submenu, with: children)
            }
        }
    }

    private func configure(_ item: NSMenuItem, with model: MenuItemModel, tab: CGFloat) {
        if let detail = model.detail {
            item.attributedTitle = Self.title(model.title, detail: detail, tab: tab, bold: model.bold)
        } else if model.bold {
            item.attributedTitle = NSAttributedString(string: model.title, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
        } else {
            item.attributedTitle = nil
        }
        if item.title != model.title { item.title = model.title }
        item.state = model.checked ? .on : .off
        item.isEnabled = model.enabled
        item.indentationLevel = model.indented ? 1 : 0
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

    // MARK: Two-column titles

    private static var font: NSFont { NSFont.menuFont(ofSize: 0) }

    /// Puts every detail column in one menu at the same position.
    private func tabLocation(for entries: [MenuEntry]) -> CGFloat {
        let widths = entries.compactMap { entry -> CGFloat? in
            guard case let .item(model) = entry, model.detail != nil else { return nil }
            return (model.title as NSString).size(withAttributes: [.font: Self.font]).width
        }
        return (widths.max() ?? 0) + 28
    }

    private static func title(_ title: String, detail: String, tab: CGFloat, bold: Bool) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: tab)]
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: bold ? NSFont.boldSystemFont(ofSize: font.pointSize) : font,
            .paragraphStyle: paragraph,
        ])
        text.append(NSAttributedString(string: "\t" + detail, attributes: [
            .font: font,
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
        ]))
        return text
    }
}
