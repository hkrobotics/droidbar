import AppKit
import DroidbarCore
import KeyboardShortcuts
import LaunchAtLogin
import SwiftUI

/// The Settings window's state. Every edit goes through `DeviceManager.editConfig`, which re-reads
/// the file first and never writes one it cannot parse.
@Observable
final class SettingsModel {
    var state: ConfigState?
    var tools: [ToolStatus] = []
    /// Why the last edit was refused.
    var error: String?

    // Drafts, reset whenever the file is re-read.
    var toolDrafts: [Tool: String] = [:]
    var selectedProfile: String?
    var profileName = ""
    var profileDescription = ""
    var profileIcon = ""
    /// The selected Profile's options as controls; its `extra` is edited as `profileExtra`.
    var profileControls = ProfileControls()
    /// Options the controls do not cover, one per line.
    var profileExtra = ""
    var newPort = ""
    /// The Custom Command being edited: an index, or -1 for a new one.
    var selectedCommand: Int?
    var commandDraft = CustomCommand(name: "", command: "")

    /// The page shown beside the sidebar.
    var page = SettingsPage.general
    /// The Profile editor is open (the list otherwise).
    var editingProfile = false

    var config: Config { state?.config ?? Config() }
    /// Editing is off while the config file has a problem.
    var locked: Bool { state == nil || state?.problem != nil }

    func load(_ state: ConfigState) {
        self.state = state
        toolDrafts = Dictionary(uniqueKeysWithValues: Tool.allCases.map { ($0, state.config.tools[$0] ?? "") })
        if let selected = selectedProfile, state.config.profile(named: selected) == nil { selectedProfile = nil }
        selectProfile(selectedProfile ?? state.config.profiles.first?.name)
        if let index = selectedCommand, index >= 0 {
            selectCommand(state.config.customCommands.indices.contains(index) ? index : nil)
        }
    }

    func selectProfile(_ name: String?) {
        selectedProfile = name
        let profile = name.flatMap(config.profile(named:))
        profileName = profile?.name ?? ""
        profileDescription = profile?.description ?? ""
        profileIcon = profile?.icon ?? ""
        profileControls = ProfileControls(options: profile?.options ?? [])
        profileExtra = Profile.optionsText(profileControls.extra)
    }

    /// The options the editor would save: the controls, then the extra options.
    var draftOptions: [String] {
        var controls = profileControls
        controls.extra = Profile.parseOptions(profileExtra)
        return controls.options
    }

    func selectCommand(_ index: Int?) {
        selectedCommand = index
        if let index, config.customCommands.indices.contains(index) {
            commandDraft = config.customCommands[index]
        } else if index == -1 {
            commandDraft = CustomCommand(name: "", command: "", target: .devices)
        }
    }
}

/// The Settings toolbar: only the system's sidebar button, kept over the sidebar.
private final class SidebarToolbar: NSObject, NSToolbarDelegate {
    private let items: [NSToolbarItem.Identifier] = [.toggleSidebar, .sidebarTrackingSeparator]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { items }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { items }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        NSToolbarItem(itemIdentifier: itemIdentifier)
    }
}

/// Owns the Settings window: created on first use, hidden (not released) when closed, reused after.
final class SettingsWindowController {
    private var window: NSWindow?
    private let toolbarItems = SidebarToolbar()
    let model = SettingsModel()
    let manager: DeviceManager

    init(manager: DeviceManager) {
        self.manager = manager
    }

    func show(tools: [ToolStatus]) {
        model.tools = tools
        model.error = nil
        reload()
        let window = window ?? makeWindow()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private static func splitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        for child in view.subviews { if let found = splitView(in: child) { return found } }
        return nil
    }

    /// Keeps the resolved tool paths current while the window is open.
    func update(tools: [ToolStatus]) {
        guard window?.isVisible == true, tools != model.tools else { return }
        model.tools = tools
    }

    func reload() {
        Task { [manager, model] in model.load(await manager.configState()) }
    }

    /// Applies an edit; on success the window shows the saved settings.
    func edit(_ change: @escaping @Sendable (inout Config) throws -> Void, then: (() -> Void)? = nil) {
        Task { [manager, model] in
            do {
                model.load(try await manager.editConfig(change))
                model.error = nil
                then?()
            } catch {
                model.error = "\(error)"
                model.load(await manager.configState())
            }
        }
    }

    func addPortReverse() {
        guard let port = PortReverses.parsePort(model.newPort) else {
            model.error = ConfigEditError.invalidPort(model.newPort).description
            return
        }
        Task { [manager, model] in
            await manager.addPortReverse(port, to: nil)
            model.newPort = ""
            model.error = nil
            model.load(await manager.configState())
        }
    }

    func removePortReverse(_ port: Int) {
        Task { [manager, model] in
            await manager.removePortReverse(port, from: nil)
            model.load(await manager.configState())
        }
    }

    func chooseRecordingsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: expandTilde(model.config.recordingsFolder))
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = NSHomeDirectory()
        let path = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
        edit { $0.recordingsFolder = path }
    }

    func revealConfigFile() {
        guard let path = model.state?.path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openConfigFile() {
        guard let path = model.state?.path else { return }
        let url = URL(fileURLWithPath: path)
        if !NSWorkspace.shared.open(url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// The smallest the window may be: the sidebar and a page side by side without clipping.
    static let minimumSize = NSSize(width: 760, height: 520)

    /// For `--open-settings`: clicks the sidebar's third row as the mouse would, and reports the
    /// window's frames and the page shown before and after.
    func debugClickSidebar() -> String {
        guard let window, let view = window.contentView else { return "no window" }
        func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews { if let found = table(in: child) { return found } }
            return nil
        }
        let before = model.page
        var clicked = "no sidebar table"
        if let table = table(in: view), table.numberOfRows > 2 {
            // Selecting tells the list's delegate exactly as a click does, without depending on the real mouse.
            table.selectRowIndexes([2], byExtendingSelection: false)
            clicked = "rows \(table.numberOfRows) selected \(table.selectedRow)"
        }
        // Press the toolbar's sidebar button twice, as a click would: shut, then open again.
        var sidebar = "no sidebar button: toolbar \(String(describing: window.toolbar?.identifier)) items \(window.toolbar?.items.map(\.itemIdentifier.rawValue) ?? [])"
        if let split = Self.splitView(in: view), let first = split.arrangedSubviews.first,
           let button = window.toolbar?.items.first(where: { $0.itemIdentifier == .toggleSidebar }) {
            sidebar = "sidebar collapsed \(split.isSubviewCollapsed(first)) width \(first.frame.width), pressing its button"
            NSApp.sendAction(button.action ?? #selector(NSSplitViewController.toggleSidebar(_:)), to: button.target, from: button)
        }
        return "window \(window.frame) content \(view.frame) page \(before) then \(model.page), \(clicked), sidebar \(sidebar)"
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsView(model: model, controller: self))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Droidbar Settings"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        // The system's own show/hide button for the sidebar, so a sidebar dragged shut comes back.
        let toolbar = NSToolbar(identifier: "DroidbarSettings")
        toolbar.delegate = toolbarItems
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.contentMinSize = Self.minimumSize
        window.setContentSize(NSSize(width: 800, height: 580))
        // Kept by this controller and reused; AppKit must not release it on close.
        window.isReleasedWhenClosed = false
        // A new name: frames saved by the earlier, narrower window would cut this one off.
        window.setFrameAutosaveName("DroidbarSettingsWindow")
        if !window.setFrameUsingName("DroidbarSettingsWindow") { window.center() }
        self.window = window
        return window
    }
}

extension SettingsWindowController {
    /// Draws a Settings page into a PNG without showing the window, for checking the design from
    /// the command line (`--run-action render-settings`).
    func renderPNG(page: SettingsPage, editProfile: String?, tools: [ToolStatus], dark: Bool) async -> Data? {
        _ = NSApplication.shared
        model.tools = tools
        model.load(await manager.configState())
        model.page = page
        if let editProfile {
            model.selectProfile(editProfile)
            model.editingProfile = true
        }
        let hosting = NSHostingView(rootView: SettingsView(model: model, controller: self))
        let size = NSSize(width: 780, height: 640)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.setContentSize(size)
        hosting.layoutSubtreeIfNeeded()
        // The split view settles its columns over a few turns of the run loop.
        try? await Task.sleep(for: .milliseconds(600))
        guard let view = window.contentView?.superview ?? window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}

// MARK: Views

/// The pages of Settings, listed in its sidebar.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general, profiles, portReverses, commands, tools

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .profiles: "Profiles"
        case .portReverses: "Port Reverses"
        case .commands: "Custom Commands"
        case .tools: "Tools"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .profiles: "slider.horizontal.3"
        case .portReverses: "arrow.left.arrow.right"
        case .commands: "terminal.fill"
        case .tools: "hammer.fill"
        }
    }

    var color: Color {
        switch self {
        case .general: .gray
        case .profiles: .blue
        case .portReverses: .green
        case .commands: .indigo
        case .tools: .orange
        }
    }
}

/// A symbol on a coloured rounded square, as System Settings draws its sidebar and rows.
struct IconTile: View {
    let symbol: String
    var color: Color = .gray
    var side: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
            .fill(color.gradient)
            .frame(width: side, height: side)
            .overlay {
                Image(systemName: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil ? "questionmark" : symbol)
                    .font(.system(size: side * 0.55, weight: .medium))
                    .foregroundStyle(.white)
            }
    }
}

struct SettingsView: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController

    var body: some View {
        NavigationSplitView {
            // The row's tag is the page itself: the selection's type without its optional.
            List(SettingsPage.allCases, selection: Binding<SettingsPage?>(get: { model.page }, set: { model.page = $0 ?? model.page })) { page in
                Label {
                    Text(page.title)
                } icon: {
                    IconTile(symbol: page.symbol, color: page.color, side: 20)
                }
                .tag(page)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 210, max: 260)
        } detail: {
            VStack(spacing: 0) {
                notices
                switch model.page {
                case .general: GeneralPage(model: model, controller: controller)
                case .profiles: ProfilesPage(model: model, controller: controller)
                case .portReverses: PortReversesPage(model: model, controller: controller)
                case .commands: CustomCommandsPage(model: model, controller: controller)
                case .tools: ToolsPage(model: model, controller: controller)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .navigationTitle(model.page == .profiles && model.editingProfile ? model.profileName : model.page.title)
        }
        .frame(minWidth: SettingsWindowController.minimumSize.width, minHeight: SettingsWindowController.minimumSize.height)
    }

    /// A problem with the config file, or why the last edit was refused, above the page.
    @ViewBuilder private var notices: some View {
        if let problem = model.state?.problem {
            notice(problem + " Fix the file, then reopen Settings.", symbol: "exclamationmark.triangle.fill", color: .orange)
        }
        if let error = model.error {
            notice(error, symbol: "xmark.octagon.fill", color: .red)
        }
    }

    private func notice(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding([.horizontal, .top], 20)
    }
}

private struct GeneralPage: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController

    var body: some View {
        Form {
            Section {
                LaunchAtLogin.Toggle("Launch at login")
            }
            Section {
                KeyboardShortcuts.Recorder("Open Droidbar", name: .openMenu)
                KeyboardShortcuts.Recorder("Quick Open an app", name: .quickOpen)
                KeyboardShortcuts.Recorder("Mirror the last used Device", name: .mirrorMostRecent)
            } header: {
                Text("Keyboard Shortcuts")
            } footer: {
                Text("Shortcuts and Launch at login are kept in this Mac's preferences, not in the config file.")
            }
            Section("Recordings") {
                LabeledContent("Save to") {
                    HStack {
                        Text(model.config.recordingsFolder).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            .foregroundStyle(.secondary)
                        Button("Choose…") { controller.chooseRecordingsFolder() }.disabled(model.locked)
                    }
                }
            }
            Section {
                LabeledContent("Location") {
                    Text(model.state?.path ?? "").lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Show in Finder") { controller.revealConfigFile() }
                    Button("Open") { controller.openConfigFile() }
                }
            } header: {
                Text("Config File")
            } footer: {
                Text("Devices, Profiles, Port Reverses and Custom Commands live in this file. It can be edited by hand or kept in your dotfiles.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct ToolsPage: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController

    var body: some View {
        Form {
            ForEach(Tool.allCases, id: \.self) { tool in
                let status = model.tools.first { $0.tool == tool }
                Section {
                    LabeledContent {
                        Text(status?.path ?? "Not found").textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(status?.path == nil ? Color.orange : Color.secondary)
                    } label: {
                        Label(tool.rawValue, systemImage: status?.path == nil ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .symbolRenderingMode(.multicolor)
                    }
                    if status?.path == nil { Text(tool.installHint).font(.callout).foregroundStyle(.secondary) }
                    HStack {
                        TextField("Use this one instead", text: draft(tool), prompt: Text("Leave empty to find it automatically"))
                        Button("Save") {
                            let path = model.toolDrafts[tool]
                            controller.edit { $0.setToolOverride(tool, path) }
                        }
                        .disabled((model.toolDrafts[tool] ?? "") == (model.config.tools[tool] ?? ""))
                    }
                    .disabled(model.locked)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func draft(_ tool: Tool) -> Binding<String> {
        Binding(get: { model.toolDrafts[tool] ?? "" }, set: { model.toolDrafts[tool] = $0 })
    }
}

// MARK: Profiles

private struct ProfilesPage: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController

    var body: some View {
        if model.editingProfile, let selected = model.selectedProfile {
            ProfileEditor(model: model, controller: controller, selected: selected)
                .disabled(model.locked)
        } else {
            Form {
                Section {
                    ForEach(model.config.profiles, id: \.name) { profile in
                        Button {
                            model.selectProfile(profile.name)
                            model.editingProfile = true
                        } label: {
                            HStack(spacing: 10) {
                                IconTile(symbol: profile.icon ?? "rectangle.on.rectangle", color: .blue, side: 26)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(profile.name)
                                    if let description = profile.description, !description.isEmpty {
                                        Text(description).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                let users = model.config.devices.filter { model.config.defaultProfile(for: $0)?.name == profile.name }.count
                                if users > 0 {
                                    Text("\(users) Device\(users == 1 ? "" : "s")").font(.callout).foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("A Profile is a way to mirror: its quality, what it shows and how the window behaves.")
                        .font(.callout).foregroundStyle(.secondary).textCase(nil)
                } footer: {
                    HStack {
                        Spacer()
                        Button("Add Profile…") { addProfile() }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(model.locked)
        }
    }

    private func addProfile() {
        var name = "New Profile"
        var n = 2
        while model.config.profile(named: name) != nil {
            name = "New Profile \(n)"
            n += 1
        }
        let options = model.config.everydayProfile?.options ?? ["--max-size=1080"]
        let chosen = name
        controller.edit({ try $0.addProfile(name: chosen, options: options) }, then: {
            model.selectProfile(chosen)
            model.editingProfile = true
        })
    }
}

/// A Profile edited with controls, plus "Extra options" for anything they do not cover.
private struct ProfileEditor: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController
    let selected: String
    @State private var confirmDelete = false

    /// Symbols offered for a Profile; any other SF Symbol name can still be typed.
    private static let icons = [
        "rectangle.on.rectangle", "sparkles", "wifi.exclamationmark", "desktopcomputer", "hand.tap", "gamecontroller",
        "play.rectangle", "camera", "headphones", "tv", "bolt", "moon", "film", "keyboard", "eye", "record.circle",
        "speaker.wave.2", "leaf", "ladybug", "star",
    ]
    private static let bitRates = ["2M", "4M", "8M", "12M", "16M", "24M"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    model.editingProfile = false
                } label: {
                    Label("All Profiles", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                Spacer()
            }
            .padding(.horizontal, 20).padding(.top, 12)
            Form {
                Section {
                    TextField("Name", text: $model.profileName)
                    TextField("Description", text: $model.profileDescription, prompt: Text("What it is for, in one line"))
                    LabeledContent("Icon") {
                        VStack(alignment: .trailing, spacing: 8) {
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 6), count: 10), spacing: 6) {
                                ForEach(Self.icons, id: \.self) { icon in
                                    Button {
                                        model.profileIcon = icon
                                    } label: {
                                        Image(systemName: icon).font(.system(size: 13))
                                            .frame(width: 30, height: 30)
                                            .foregroundStyle(model.profileIcon == icon ? Color.white : Color.primary)
                                            .background(model.profileIcon == icon ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.07)),
                                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .help(icon)
                                }
                            }
                            if !model.profileIcon.isEmpty, !Self.icons.contains(model.profileIcon) {
                                Label(model.profileIcon, systemImage: model.profileIcon).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Video") {
                    Picker("Shows", selection: $model.profileControls.source) {
                        ForEach(ProfileControls.Source.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Resolution", selection: $model.profileControls.maxSize) {
                        Text("Full").tag(Int?.none)
                        ForEach(choices(ProfileControls.maxSizeChoices, current: model.profileControls.maxSize), id: \.self) {
                            Text(verbatim: "\($0)p").tag(Int?.some($0))
                        }
                    }
                    Picker("Frame rate", selection: $model.profileControls.maxFPS) {
                        Text("No limit").tag(Int?.none)
                        ForEach(choices(ProfileControls.maxFPSChoices, current: model.profileControls.maxFPS), id: \.self) {
                            Text(verbatim: "\($0) fps").tag(Int?.some($0))
                        }
                    }
                    Picker("Bitrate", selection: $model.profileControls.bitRate) {
                        Text("Automatic").tag("")
                        ForEach(bitRateChoices, id: \.self) { Text($0.replacingOccurrences(of: "M", with: " Mbps")).tag($0) }
                    }
                    Picker("Codec", selection: $model.profileControls.codec) {
                        Text("H.264 (works everywhere)").tag(String?.none)
                        Text("H.265 (sharper)").tag(String?.some("h265"))
                        Text("AV1").tag(String?.some("av1"))
                        if model.profileControls.codec == "h264" { Text("H.264").tag(String?.some("h264")) }
                    }
                }
                Section("Window and Device") {
                    Toggle("Play the Device's sound on this Mac", isOn: $model.profileControls.audio)
                    Toggle("Keep the window on top", isOn: $model.profileControls.alwaysOnTop)
                    Toggle("Open full screen", isOn: $model.profileControls.fullscreen)
                    Toggle("Turn the Device's screen off", isOn: $model.profileControls.screenOff)
                    Toggle("Keep the Device awake", isOn: $model.profileControls.stayAwake)
                    Toggle("Show touches", isOn: $model.profileControls.showTouches)
                    Toggle("View only, no control", isOn: $model.profileControls.viewOnly)
                }
                Section {
                    Picker("Lock orientation", selection: $model.profileControls.orientation) {
                        Text("Follow the Device").tag("")
                        ForEach([0, 90, 180, 270], id: \.self) { angle in
                            Text(String(angle) + "°").tag("@" + String(angle))
                        }
                    }
                    TextField("Crop", text: $model.profileControls.crop, prompt: Text("width:height:x:y, in pixels"))
                    if !model.profileControls.validFrame {
                        Text("Crop needs a positive width and height, and offsets of zero or more.").foregroundStyle(.red)
                    }
                    LabeledContent("Extra scrcpy options") {
                        TextEditor(text: $model.profileExtra)
                            .font(.system(.callout, design: .monospaced))
                            .frame(minHeight: 54)
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    }
                } header: {
                    Text("Advanced")
                } footer: {
                    Text("One option per line. Placeholders: {recordings}, {name}, {serial}, {timestamp}")
                }
            }
            .formStyle(.grouped)
            Divider()
            let users = model.config.devices.filter { $0.profile == selected }.count
            HStack {
                Button("Delete Profile…", role: .destructive) { confirmDelete = true }
                Text(users == 0 ? "" : "Chosen as default by \(users) Device\(users == 1 ? "" : "s")")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(!model.profileControls.validFrame)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .confirmationDialog("Delete \(selected)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                controller.edit({ try $0.deleteProfile(selected) }, then: { model.editingProfile = false })
            }
        } message: {
            Text("Devices that use it fall back to their Kind's default (Everyday for a Phone, TV for a TV).")
        }
    }

    private var bitRateChoices: [String] {
        let current = model.profileControls.bitRate
        return current.isEmpty || Self.bitRates.contains(current) ? Self.bitRates : Self.bitRates + [current]
    }

    private func save() {
        let newName = model.profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = model.draftOptions
        let description = model.profileDescription
        let icon = model.profileIcon
        controller.edit({ config in
            try config.updateProfile(selected, newName: newName, options: options, description: description, icon: icon)
        }, then: { model.selectProfile(newName) })
    }

    /// The offered values, plus the Profile's own when it is not one of them.
    private func choices(_ values: [Int], current: Int?) -> [Int] {
        guard let current, !values.contains(current) else { return values }
        return (values + [current]).sorted()
    }
}

// MARK: Port Reverses

private struct PortReversesPage: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController

    var body: some View {
        Form {
            Section {
                if model.config.portReverses.isEmpty {
                    Text("No shared ports yet").foregroundStyle(.secondary)
                }
                ForEach(model.config.portReverses, id: \.self) { port in
                    HStack {
                        Text(verbatim: "Port \(port)").monospacedDigit()
                        Spacer()
                        Button {
                            controller.removePortReverse(port)
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                        }
                        .buttonStyle(.borderless)
                        .help(Text(verbatim: "Remove port \(port)"))
                    }
                }
                HStack {
                    TextField("Add a port", text: $model.newPort, prompt: Text("8081"))
                        .onSubmit { controller.addPortReverse() }
                    Button("Add") { controller.addPortReverse() }.disabled(model.newPort.isEmpty)
                }
            } header: {
                Text("Shared with every Device")
            } footer: {
                Text("A Port Reverse makes a port on the Device reach the same port on this Mac, so an app on the Device can talk to a server running here. Shared ports apply to every Device and running emulator; a single Device's extra ports are under Connection on its page.")
            }
        }
        .formStyle(.grouped)
        .disabled(model.locked)
    }
}

// MARK: Custom Commands

private struct CustomCommandsPage: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController

    var body: some View {
        Form {
            if let selected = model.selectedCommand {
                Section(selected == -1 ? "New Command" : "Edit Command") {
                    TextField("Name", text: $model.commandDraft.name)
                    TextField("Command", text: $model.commandDraft.command, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(3...6)
                    Picker("Shown for", selection: $model.commandDraft.target) {
                        ForEach(CommandTarget.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    HStack {
                        if selected >= 0 {
                            Button("Delete", role: .destructive) { delete(selected) }
                        }
                        Spacer()
                        Button("Cancel") { model.selectCommand(nil) }
                        Button(selected == -1 ? "Add" : "Save") { save(selected) }.keyboardShortcut(.defaultAction)
                            .disabled(model.commandDraft.name.isEmpty || model.commandDraft.command.isEmpty)
                    }
                }
                Section {} footer: {
                    Text("Placeholders are inserted already quoted: {serial} (adb address), {ip}, {name}, {udid}. The command runs with zsh -lc, with ADB and ANDROID_SERIAL set.")
                }
            } else {
                Section {
                    if model.config.customCommands.isEmpty {
                        Text("No Custom Commands yet").foregroundStyle(.secondary)
                    }
                    ForEach(Array(model.config.customCommands.enumerated()), id: \.offset) { index, command in
                        Button {
                            model.selectCommand(index)
                        } label: {
                            HStack(spacing: 10) {
                                IconTile(symbol: "terminal.fill", color: .indigo, side: 26)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(command.name)
                                    Text(command.command).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Text(command.target.label).font(.callout).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Your own shell commands, shown on a Device's, emulator's or simulator's page.")
                        .font(.callout).foregroundStyle(.secondary).textCase(nil)
                } footer: {
                    HStack {
                        Spacer()
                        Button("Add Command…") { model.selectCommand(-1) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(model.locked)
    }

    private func save(_ selected: Int) {
        let command = model.commandDraft
        if selected == -1 {
            controller.edit({ try $0.addCustomCommand(command) }, then: { model.selectCommand(nil) })
        } else {
            controller.edit({ try $0.updateCustomCommand(at: selected, command) }, then: { model.selectCommand(nil) })
        }
    }

    private func delete(_ index: Int) {
        controller.edit({ try $0.deleteCustomCommand(at: index) }, then: { model.selectCommand(nil) })
    }
}
