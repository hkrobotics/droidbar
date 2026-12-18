import AppKit
import DroidbarCore
import SwiftUI

/// What the status panel shows: the menu's entries and which page of them is open.
@Observable
final class PanelModel {
    var entries: [MenuEntry] = []
    /// The rows opened from the root, by position: a Device, then "Connection", and so on.
    var path: [Int] = []
    /// The direction of the last page change, for its transition.
    var forward = true

    struct Page {
        /// The row this page was opened from. Nil on the root page.
        var item: MenuItemModel?
        var entries: [MenuEntry]
    }

    var page: Page {
        var page = Page(item: nil, entries: entries)
        for index in path {
            guard page.entries.indices.contains(index), case let .item(item) = page.entries[index],
                  let children = item.children else { break }
            page = Page(item: item, entries: children)
        }
        return page
    }

    /// Drops the part of the path that no longer leads to a page, after the entries changed.
    func clampPath() {
        var entries = entries
        var valid: [Int] = []
        for index in path {
            guard entries.indices.contains(index), case let .item(item) = entries[index],
                  let children = item.children else { break }
            valid.append(index)
            entries = children
        }
        if valid != path { path = valid }
    }

    func open(_ index: Int) {
        forward = true
        path.append(index)
    }

    func back() {
        guard !path.isEmpty else { return }
        forward = false
        path.removeLast()
    }
}

enum PanelMetrics {
    static let width: CGFloat = 360
    static let inset: CGFloat = 14
    static let rowInset: CGFloat = 6
    static let cornerRadius: CGFloat = 16
}

// MARK: Icons

extension MenuIcon {
    /// The symbol's name on this system: "smartphone" is the platform-neutral phone, which older
    /// systems lack.
    var resolvedSymbol: String {
        if symbol == "smartphone", NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil { return "iphone" }
        return symbol
    }

    /// The colour a status tint stands for. Nil: no status to show.
    var statusColor: Color? {
        switch tint {
        case .plain, .dim: nil
        case .green: .green
        case .blue: .blue
        case .red: .red
        case .orange: .orange
        }
    }
}

/// A Device's round badge, as the system's panels show a network or a speaker: filled with the
/// status colour when there is one, grey otherwise.
private struct Badge: View {
    let icon: MenuIcon
    var side: CGFloat = 30

    var body: some View {
        Circle()
            .fill(icon.statusColor.map { AnyShapeStyle($0.gradient) } ?? AnyShapeStyle(Color.primary.opacity(0.1)))
            .frame(width: side, height: side)
            .overlay {
                Image(systemName: icon.resolvedSymbol)
                    .font(.system(size: side * 0.47, weight: .medium))
                    .foregroundStyle(icon.statusColor == nil ? AnyShapeStyle(icon.tint == .dim ? .secondary : .primary)
                        : AnyShapeStyle(.white))
            }
    }
}

/// A row's small leading icon: the app's own icon when it has been read, else the symbol.
private struct SmallIcon: View {
    let icon: MenuIcon

    var body: some View {
        Group {
            if let app = icon.app, let image = AppIconStore.image(device: app.device, package: app.package, side: 20) {
                Image(nsImage: image)
            } else {
                Image(systemName: icon.resolvedSymbol)
                    .font(.system(size: 13))
                    .foregroundStyle(icon.statusColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
            }
        }
        .frame(width: 22, height: 20)
    }
}

/// A row's short right-hand text. A battery level ("82%", "82% ⚡") gets the system's battery
/// symbol beside it, with the bolt inside while charging.
private struct DetailText: View {
    let text: String

    init(_ text: String) { self.text = text }

    private var label: String { text.replacingOccurrences(of: " ⚡", with: "") }

    /// The battery symbol for a level, or nil when the text is not one.
    private var battery: String? {
        guard label.hasSuffix("%"), let level = Int(label.dropLast()) else { return nil }
        if text.hasSuffix("⚡") { return "battery.100percent.bolt" }
        switch level {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 12))
            if let battery { Image(systemName: battery).font(.system(size: 14)).symbolRenderingMode(.hierarchical) }
        }
        .foregroundStyle(.secondary).lineLimit(1)
    }
}

// MARK: Rows

/// The hover highlight of the system's panels: a soft rounded fill.
private struct Highlight: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(active ? 0.1 : 0))
        }
    }
}

private struct RowView: View {
    let item: MenuItemModel
    let perform: () -> Void
    let open: () -> Void
    @State private var hovering = false
    @State private var hoveringChevron = false

    private var isNote: Bool { item.action == nil && item.children == nil }
    private var isLarge: Bool { item.icon?.large == true }
    /// A row that both acts and opens a page (a Device): the chevron is its own button.
    private var splits: Bool { item.action != nil && item.children != nil }

    var body: some View {
        if isNote { note } else { row }
    }

    /// Something to read, not to click: a warning, a status, a hint.
    private var note: some View {
        HStack(alignment: .top, spacing: 10) {
            if let icon = item.icon {
                if icon.large { Badge(icon: icon) } else { SmallIcon(icon: icon) }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: item.icon == nil ? 11 : 13))
                    .foregroundStyle(item.icon == nil ? .secondary : .primary)
                if let subtitle = item.subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PanelMetrics.inset)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var row: some View {
        HStack(spacing: 0) {
            Button(action: item.action == nil ? open : perform) {
                HStack(spacing: 10) {
                    if let icon = item.icon {
                        if icon.large { Badge(icon: icon) } else { SmallIcon(icon: icon) }
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                        if let subtitle = item.subtitle {
                            Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(isLarge ? 1 : 2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 6)
                    if let detail = item.detail {
                        DetailText(detail).layoutPriority(1)
                    }
                    if item.action?.isSwitch == true {
                        Toggle("", isOn: .constant(item.checked)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                            .allowsHitTesting(false)
                    } else if item.checked {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tint)
                    }
                    if item.children != nil, !splits {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                }
                .padding(.leading, PanelMetrics.inset - PanelMetrics.rowInset)
                .padding(.trailing, splits ? 4 : PanelMetrics.inset - PanelMetrics.rowInset)
                .padding(.vertical, isLarge ? 6 : 5)
                .frame(minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item.title + (item.subtitle.map { "\n" + $0 } ?? ""))
            if splits {
                Button(action: open) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(hoveringChevron ? .primary : .secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary.opacity(hoveringChevron ? 0.14 : 0.07)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { hoveringChevron = $0 }
                .padding(.trailing, PanelMetrics.inset - PanelMetrics.rowInset - 2)
                .help("More for \(item.title)")
                .accessibilityLabel("More for \(item.title)")
            }
        }
        .modifier(Highlight(active: hovering && item.enabled))
        .padding(.horizontal, PanelMetrics.rowInset)
        .onHover { hovering = $0 }
        .disabled(!item.enabled)
        .opacity(item.enabled ? 1 : 0.4)
    }
}

/// One of a Device's most used actions: a large round button with a short label.
private struct TileView: View {
    let item: MenuItemModel
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Circle()
                    .fill(fill)
                    .frame(width: 44, height: 44)
                    .overlay {
                        Image(systemName: item.icon?.resolvedSymbol ?? "circle")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(item.icon?.statusColor == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
                    }
                    .overlay(alignment: .topTrailing) {
                        // Only a count is short enough to sit on the button (open App Windows).
                        if let detail = item.detail, Int(detail) != nil {
                            Text(detail).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(Circle().fill(.blue))
                                .offset(x: 3, y: -3)
                        }
                    }
                Text(item.caption ?? item.title).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(!item.enabled)
        .opacity(item.enabled ? 1 : 0.4)
        .help(item.title)
        .accessibilityLabel(item.title)
    }

    private var fill: AnyShapeStyle {
        if let color = item.icon?.statusColor { return AnyShapeStyle(color.gradient.opacity(hovering ? 0.85 : 1)) }
        return AnyShapeStyle(Color.primary.opacity(hovering ? 0.18 : 0.1))
    }
}

/// The rows of one page.
private struct RowsView: View {
    let entries: [MenuEntry]
    /// Rows the page's header shows as buttons instead.
    let hidden: Set<Int>
    let perform: (MenuItemModel) -> Void
    let open: (Int) -> Void

    private enum Block: Identifiable {
        case tiles(Int, [(Int, MenuItemModel)])
        case separator(Int)
        case header(Int, String)
        case item(Int, MenuItemModel)

        var id: Int {
            switch self {
            case let .tiles(id, _), let .separator(id), let .header(id, _), let .item(id, _): id
            }
        }
    }

    private var blocks: [Block] {
        var blocks: [Block] = []
        for (index, entry) in entries.enumerated() where !hidden.contains(index) {
            switch entry {
            case .separator:
                // No rule at the top, and never two in a row (a hidden row may have sat between).
                if case .separator? = blocks.last { continue }
                if !blocks.isEmpty { blocks.append(.separator(index)) }
            case let .header(title):
                blocks.append(.header(index, title))
            case let .item(item):
                if item.tile, case let .tiles(id, tiles)? = blocks.last {
                    blocks[blocks.count - 1] = .tiles(id, tiles + [(index, item)])
                } else if item.tile {
                    blocks.append(.tiles(index, [(index, item)]))
                } else {
                    blocks.append(.item(index, item))
                }
            }
        }
        if case .separator? = blocks.last { blocks.removeLast() }
        return blocks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks) { block in
                switch block {
                case let .tiles(_, tiles):
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(tiles, id: \.0) { index, item in
                            TileView(item: item) { item.children != nil ? open(index) : perform(item) }
                        }
                    }
                    .padding(.horizontal, PanelMetrics.inset - 4)
                    .padding(.vertical, 8)
                case .separator:
                    rule
                case let .header(id, title):
                    if id != blocks.first?.id { rule }
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, PanelMetrics.inset)
                        .padding(.top, 3).padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                case let .item(index, item):
                    RowView(item: item, perform: { perform(item) }, open: { open(index) })
                }
            }
        }
    }

    private var rule: some View {
        Divider().padding(.horizontal, PanelMetrics.inset).padding(.vertical, 6)
    }
}

// MARK: The panel

/// A round button in a page's header, as the system's panels have.
private struct HeaderButton: View {
    let symbol: String
    let help: String
    var enabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.16 : 0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .help(help)
        .accessibilityLabel(help)
    }
}

struct PanelRootView: View {
    @Bindable var model: PanelModel
    /// The tallest the rows may be before they scroll. Nil never scrolls (rendering to an image).
    var maxRowsHeight: CGFloat?
    let perform: (MenuItemModel) -> Void
    @State private var rowsHeight: CGFloat = 0

    /// Root rows shown as buttons beside the title.
    private static let headerActions: [MenuAction] = [.scanNetwork, .addDeviceByIP]

    var body: some View {
        let page = model.page
        let isRoot = model.path.isEmpty
        let promoted: [(Int, MenuItemModel)] = isRoot ? page.entries.enumerated().compactMap { index, entry in
            guard case let .item(item) = entry, let action = item.action, Self.headerActions.contains(action) else { return nil }
            return (index, item)
        } : []
        VStack(alignment: .leading, spacing: 0) {
            header(page, promoted: promoted)
            let rows = RowsView(entries: page.entries, hidden: Set(promoted.map(\.0)), perform: perform,
                                open: { index in withAnimation(.snappy(duration: 0.2)) { model.open(index) } })
                .padding(.bottom, 8)
            if let maxRowsHeight {
                ScrollView {
                    rows.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { rowsHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(max(rowsHeight, 1), maxRowsHeight))
            } else {
                rows
            }
        }
        .frame(width: PanelMetrics.width)
        .id(model.path)
        .transition(.asymmetric(insertion: .move(edge: model.forward ? .trailing : .leading).combined(with: .opacity),
                                removal: .opacity))
    }

    @ViewBuilder
    private func header(_ page: PanelModel.Page, promoted: [(Int, MenuItemModel)]) -> some View {
        HStack(spacing: 8) {
            if let item = page.item {
                HeaderButton(symbol: "chevron.left", help: "Back") {
                    withAnimation(.snappy(duration: 0.2)) { model.back() }
                }
                if let icon = item.icon, icon.large { Badge(icon: icon, side: 26) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    if let subtitle = item.subtitle, item.icon?.large == true {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if item.icon?.large == true, let detail = item.detail {
                    DetailText(detail).layoutPriority(1)
                }
            } else {
                Text("Droidbar").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                ForEach(promoted, id: \.0) { _, item in
                    HeaderButton(symbol: item.icon?.resolvedSymbol ?? "circle", help: item.title, enabled: item.enabled) {
                        perform(item)
                    }
                }
            }
        }
        .padding(.horizontal, PanelMetrics.inset)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(minHeight: 46)
    }
}

extension MenuAction {
    /// An on/off setting: shown as a switch, and the panel stays open when it is flipped.
    var isSwitch: Bool {
        switch self {
        case .toggleAudio, .toggleAlwaysOnTop, .toggleScreenOff, .toggleStayAwake, .togglePinnedPort, .toggleAutoConnect,
             .toggleNotifications, .everyday30:
            true
        default:
            false
        }
    }

    /// The panel stays open after an action whose whole effect is on the Device or in the panel
    /// itself: a setting, a command that acts at once and may be pressed again (volume, dark
    /// mode), or a change the panel then shows (connecting, a scan's results, a removed port).
    ///
    /// It closes after anything that puts something on the Mac's screen (a window, a dialog, a
    /// file chooser), starts or stops Mirroring or a recording, or leaves its result elsewhere
    /// (the clipboard, a file), and after Custom Commands, which may do any of these.
    var keepsPanelOpen: Bool {
        switch self {
        case .setDefaultProfile, .setMaxSize, .control, .cameraZoom, .connect, .disconnect, .scanNetwork, .removePortReverse: true
        case let .developer(_, kind): ["dark", "clean", "restore"].contains(kind)
        case let .send(_, kind): ["link", "text"].contains(kind)
        default: isSwitch
        }
    }
}
