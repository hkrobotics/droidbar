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

/// Owns the Settings window: created on first use, hidden (not released) when closed, reused after.
final class SettingsWindowController {
    private var window: NSWindow?
    let model = SettingsModel()
    private let manager: DeviceManager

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

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsView(model: model, controller: self))
        hosting.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: hosting)
        window.title = "Droidbar Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        // Kept by this controller and reused; AppKit must not release it on close.
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("DroidbarSettings")
        if !window.setFrameUsingName("DroidbarSettings") { window.center() }
        self.window = window
        return window
    }
}

// MARK: Views

struct SettingsView: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem = model.state?.problem {
                Label(problem + " Fix the file, then reopen Settings.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding([.horizontal, .top], 16)
            }
            TabView {
                GeneralTab(model: model, controller: controller)
                    .tabItem { Label("General", systemImage: "gearshape") }
                ToolsTab(model: model, controller: controller)
                    .tabItem { Label("Tools", systemImage: "hammer") }
                ProfilesTab(model: model, controller: controller)
                    .tabItem { Label("Profiles", systemImage: "slider.horizontal.3") }
                PortReversesTab(model: model, controller: controller)
                    .tabItem { Label("Port Reverses", systemImage: "arrow.left.arrow.right") }
                CustomCommandsTab(model: model, controller: controller)
                    .tabItem { Label("Custom Commands", systemImage: "terminal") }
            }
            .padding(16)
            if let error = model.error {
                Text(error)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding([.horizontal, .bottom], 16)
            }
        }
        .frame(width: 680, height: 600)
    }
}

private struct GeneralTab: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController

    var body: some View {
        Form {
            Section {
                LaunchAtLogin.Toggle("Launch at login")
                KeyboardShortcuts.Recorder("Open menu:", name: .openMenu)
                KeyboardShortcuts.Recorder("Quick Open:", name: .quickOpen)
                KeyboardShortcuts.Recorder("Mirror most recently used Device:", name: .mirrorMostRecent)
            } footer: {
                Text("Kept in this Mac's preferences, not in the config file.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Recordings") {
                LabeledContent("Folder") {
                    HStack {
                        Text(model.config.recordingsFolder).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button("Choose…") { controller.chooseRecordingsFolder() }.disabled(model.locked)
                    }
                }
            }
            Section("Config file") {
                Text(model.state?.path ?? "").lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                HStack {
                    Button("Reveal Config File") { controller.revealConfigFile() }
                    Button("Open Config File") { controller.openConfigFile() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ToolsTab: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController

    var body: some View {
        Form {
            ForEach(Tool.allCases, id: \.self) { tool in
                let status = model.tools.first { $0.tool == tool }
                Section(tool.rawValue) {
                    LabeledContent("Using") {
                        Text(status?.path ?? "Not found").textSelection(.enabled)
                            .foregroundStyle(status?.path == nil ? Color.orange : Color.primary)
                    }
                    if status?.path == nil { Text(tool.installHint).font(.caption).foregroundStyle(.secondary) }
                    HStack {
                        TextField("Override", text: draft(tool), prompt: Text("Leave empty to find it"))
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

private struct ProfilesTab: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController
    @State private var confirmDelete = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                List(selection: Binding(get: { model.selectedProfile }, set: { model.selectProfile($0) })) {
                    ForEach(model.config.profiles, id: \.name) { profile in
                        Text(profile.name).tag(Optional(profile.name))
                    }
                }
                HStack {
                    Button { addProfile() } label: { Image(systemName: "plus") }
                    Button { confirmDelete = true } label: { Image(systemName: "minus") }
                        .disabled(model.selectedProfile == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(6)
            }
            .frame(width: 180)
            .disabled(model.locked)

            if let selected = model.selectedProfile {
                ProfileEditor(model: model, selected: selected, onSave: { save(selected) })
                    .disabled(model.locked)
            } else {
                Text("No Profile selected").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .confirmationDialog("Delete \(model.selectedProfile ?? "")?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                guard let name = model.selectedProfile else { return }
                controller.edit { try $0.deleteProfile(name) }
            }
        } message: {
            Text("Devices that use it fall back to their Kind's default (Everyday for a Phone, TV for a TV).")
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
        controller.edit({ try $0.addProfile(name: chosen, options: options) }, then: { model.selectProfile(chosen) })
    }

    private func save(_ selected: String) {
        let newName = model.profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = model.draftOptions
        let description = model.profileDescription
        let icon = model.profileIcon
        controller.edit({ config in
            try config.updateProfile(selected, newName: newName, options: options, description: description, icon: icon)
        }, then: { model.selectProfile(newName) })
    }
}

/// A Profile edited with controls, plus "Extra options" for anything they do not cover.
private struct ProfileEditor: View {
    @Bindable var model: SettingsModel
    let selected: String
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                Form {
                    Section {
                        TextField("Name", text: $model.profileName)
                        TextField("Description", text: $model.profileDescription, prompt: Text("What it is for, in one line"))
                        LabeledContent("Icon") {
                            HStack {
                                TextField("Icon", text: $model.profileIcon, prompt: Text("SF Symbol name"))
                                    .labelsHidden()
                                Image(systemName: model.profileIcon.isEmpty ? "questionmark.square.dashed" : model.profileIcon)
                                    .frame(width: 20)
                            }
                        }
                    }
                    Section("Video") {
                        Picker("Source", selection: $model.profileControls.source) {
                            ForEach(ProfileControls.Source.allCases) { Text($0.label).tag($0) }
                        }
                        Picker("Resolution", selection: $model.profileControls.maxSize) {
                            Text("Full").tag(Int?.none)
                            ForEach(choices(ProfileControls.maxSizeChoices, current: model.profileControls.maxSize), id: \.self) {
                                Text("\($0)p").tag(Int?.some($0))
                            }
                        }
                        Picker("Frame rate", selection: $model.profileControls.maxFPS) {
                            Text("No cap").tag(Int?.none)
                            ForEach(choices(ProfileControls.maxFPSChoices, current: model.profileControls.maxFPS), id: \.self) {
                                Text("\($0) fps").tag(Int?.some($0))
                            }
                        }
                        TextField("Bitrate", text: $model.profileControls.bitRate, prompt: Text("scrcpy's default, e.g. 8M"))
                        Picker("Codec", selection: $model.profileControls.codec) {
                            Text("H.264 (default)").tag(String?.none)
                            Text("H.265").tag(String?.some("h265"))
                            Text("AV1").tag(String?.some("av1"))
                            Text("H.264").tag(String?.some("h264"))
                        }
                    }
                    Section("Capture") {
                        TextField("Crop", text: $model.profileControls.crop, prompt: Text("width:height:x:y"))
                        Picker("Lock orientation", selection: $model.profileControls.orientation) {
                            Text("Automatic").tag("")
                            ForEach([0, 90, 180, 270], id: \.self) { angle in
                                Text(String(angle) + "°").tag("@" + String(angle))
                            }
                        }
                        if !model.profileControls.validFrame { Text("Enter positive dimensions and nonnegative offsets in pixels.").foregroundStyle(.red) }
                    }
                    Section("Behaviour") {
                        Toggle("Audio", isOn: $model.profileControls.audio)
                        Toggle("Always on top", isOn: $model.profileControls.alwaysOnTop)
                        Toggle("Turn device screen off", isOn: $model.profileControls.screenOff)
                        Toggle("Keep device awake", isOn: $model.profileControls.stayAwake)
                        Toggle("Show touches", isOn: $model.profileControls.showTouches)
                        Toggle("View only (no control)", isOn: $model.profileControls.viewOnly)
                        Toggle("Full screen", isOn: $model.profileControls.fullscreen)
                    }
                    Section {
                        TextEditor(text: $model.profileExtra)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 60)
                    } header: {
                        Text("Extra options, one per line")
                    } footer: {
                        Text("Anything else scrcpy accepts. Placeholders: {recordings}, {name}, {serial}, {timestamp}")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
            }
            let users = model.config.devices.filter { $0.profile == selected }.count
            HStack {
                Text(users == 0 ? "No Device has it as its default" : "Default Profile of \(users) Device\(users == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Save", action: onSave).keyboardShortcut(.defaultAction).disabled(!model.profileControls.validFrame)
            }
        }
    }

    /// The offered values, plus the Profile's own when it is not one of them.
    private func choices(_ values: [Int], current: Int?) -> [Int] {
        guard let current, !values.contains(current) else { return values }
        return (values + [current]).sorted()
    }
}

private struct PortReversesTab: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Shared Port Reverses apply to every Device and running emulator: the port on the device reaches the same port on this Mac. Per-Device extras are in each Device's menu.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                if model.config.portReverses.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                }
                ForEach(model.config.portReverses, id: \.self) { port in
                    HStack {
                        Text("tcp:\(port)").font(.system(.body, design: .monospaced))
                        Spacer()
                        Button("Remove") { controller.removePortReverse(port) }
                    }
                }
            }
            HStack {
                TextField("Port", text: $model.newPort, prompt: Text("8081"))
                    .frame(width: 120)
                    .onSubmit { controller.addPortReverse() }
                Button("Add") { controller.addPortReverse() }.disabled(model.newPort.isEmpty)
            }
        }
        .disabled(model.locked)
    }
}

private struct CustomCommandsTab: View {
    @Bindable var model: SettingsModel
    let controller: SettingsWindowController

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                List(selection: Binding(get: { model.selectedCommand }, set: { model.selectCommand($0) })) {
                    ForEach(Array(model.config.customCommands.enumerated()), id: \.offset) { index, command in
                        Text(command.name).tag(Optional(index))
                    }
                    if model.selectedCommand == -1 {
                        Text("New Command").italic().tag(Optional(-1))
                    }
                }
                HStack {
                    Button { model.selectCommand(-1) } label: { Image(systemName: "plus") }
                    Button { delete() } label: { Image(systemName: "minus") }
                        .disabled((model.selectedCommand ?? -1) < 0)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(6)
            }
            .frame(width: 180)

            if let selected = model.selectedCommand {
                Form {
                    TextField("Name", text: $model.commandDraft.name)
                    TextField("Command", text: $model.commandDraft.command, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(3...6)
                    Picker("Shown for", selection: $model.commandDraft.target) {
                        ForEach(CommandTarget.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Text("Placeholders, inserted already quoted: {serial} (adb address), {ip}, {name}, {udid}. Runs with zsh -lc, ADB and ANDROID_SERIAL set.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button(selected == -1 ? "Add" : "Save") { save(selected) }.keyboardShortcut(.defaultAction)
                    }
                }
                .formStyle(.columns)
            } else {
                Text("No Custom Command selected").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .disabled(model.locked)
    }

    private func save(_ selected: Int) {
        let command = model.commandDraft
        if selected == -1 {
            let index = model.config.customCommands.count
            controller.edit({ try $0.addCustomCommand(command) }, then: { model.selectCommand(index) })
        } else {
            controller.edit { try $0.updateCustomCommand(at: selected, command) }
        }
    }

    private func delete() {
        guard let index = model.selectedCommand, index >= 0 else { return }
        controller.edit({ try $0.deleteCustomCommand(at: index) }, then: { model.selectCommand(nil) })
    }
}
