import AppKit
import KeyboardShortcuts
import DroidbarCore
import SwiftUI

/// The All Apps window's state for one Device.
@Observable
final class AllAppsModel {
    let deviceID: DeviceID
    var deviceName: String
    var apps: [AndroidApp] = []
    var loading = false
    var error: String?
    var pickerTitle: String?
    var muted: MutedApps?
    var save: (() -> Void)?
    var query = ""
    var showSystem = false
    /// Packages pinned to the Device's "Open App" menu.
    var pinned: Set<String> = []
    /// Bumped each time the window is shown, to put the caret in the search field.
    var focusRequest = 0
    /// Bumped when icons have been read, so the rows look again.
    var iconVersion = 0

    init(deviceID: DeviceID, deviceName: String) {
        self.deviceID = deviceID
        self.deviceName = deviceName
    }

    var filtered: [AndroidApp] { AppListParser.filter(apps, query: query, showSystem: showSystem) }
    var hiddenSystemMatches: Int {
        showSystem ? 0 : AppListParser.filter(apps, query: query, showSystem: true).count - filtered.count
    }
}

struct AllAppsView: View {
    @Bindable var model: AllAppsModel
    let onOpen: (AndroidApp) -> Void
    let onPin: (AndroidApp) -> Void
    let onRefresh: () -> Void
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Search apps", text: $model.query, prompt: Text("Search by name or package"))
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .onSubmit { if let first = model.filtered.first { onOpen(first) } }
                Toggle("Show system apps", isOn: $model.showSystem)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .fixedSize()
                Button(action: onRefresh) {
                    if model.loading {
                        ProgressView().controlSize(.small).frame(width: 16, height: 16)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .help("Read the app list from the Device again")
                .disabled(model.loading)
            }
            .padding(12)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            if let muted = model.muted {
                HStack {
                    Text("\(muted.packages.count) muted")
                    Spacer()
                    Button("Save") { model.save?() }
                }.padding(12)
            }
        }
        .frame(minWidth: 420, idealWidth: 460, minHeight: 360, idealHeight: 560)
        .onAppear { searchFocused = true }
        .onChange(of: model.focusRequest) { searchFocused = true }
    }

    @ViewBuilder private var content: some View {
        if model.apps.isEmpty, model.loading {
            VStack(spacing: 10) {
                ProgressView()
                Text("Reading the apps on \(model.deviceName)…").foregroundStyle(.secondary)
                Text("This takes a few seconds.").font(.caption).foregroundStyle(.tertiary)
            }
        } else if model.apps.isEmpty, let error = model.error {
            ContentUnavailableView {
                Label("Could not list apps", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again", action: onRefresh)
            }
        } else if model.apps.isEmpty {
            ContentUnavailableView("No apps", systemImage: "square.grid.2x2",
                                   description: Text("Refresh to read the list from \(model.deviceName)."))
        } else if model.filtered.isEmpty {
            ContentUnavailableView {
                Label(model.query.isEmpty ? "No user apps" : "No matches", systemImage: "magnifyingglass")
            } description: {
                if model.hiddenSystemMatches > 0 {
                    Text("\(model.hiddenSystemMatches) system app\(model.hiddenSystemMatches == 1 ? "" : "s") match. Turn on Show system apps to see them.")
                } else if !model.query.isEmpty {
                    Text("Nothing matches “\(model.query)”.")
                }
            }
        } else {
            List(model.filtered) { app in
                AppRow(deviceID: model.deviceID, app: app, icon: icon(app), pickerTitle: model.pickerTitle, muted: model.muted?.packages.contains(app.package), pinned: model.pinned.contains(app.package), onOpen: { onOpen(app) }, onPin: { onPin(app) })
            }
            .listStyle(.plain)
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.red).padding(6)
            }
        }
    }
}

extension AllAppsView {
    func icon(_ app: AndroidApp) -> NSImage? {
        _ = model.iconVersion
        return AppIconStore.image(device: model.deviceID, package: app.package, side: 28)
    }
}

private struct AppRow: View {
    let deviceID: DeviceID
    let app: AndroidApp
    let icon: NSImage?
    let pickerTitle: String?
    let muted: Bool?
    let pinned: Bool
    let onOpen: () -> Void
    let onPin: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let muted {
                Toggle("Muted", isOn: Binding(get: { muted }, set: { _ in onOpen() }))
                    .labelsHidden()
            } else if pickerTitle == nil {
                if pinned {
                    KeyboardShortcuts.Recorder("", name: .init(AppWindow.preferenceKey(deviceID, app.package)))
                }
                Button(action: onPin) {
                    Image(systemName: pinned ? "star.fill" : "star")
                        .foregroundStyle(pinned ? Color.yellow : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(pinned ? "Unpin from the Open App menu" : "Pin to the Open App menu")
            }
            Button(action: onOpen) {
                HStack {
                    Group {
                        if let icon {
                            Image(nsImage: icon)
                        } else {
                            Image(systemName: "app.dashed").font(.system(size: 22)).foregroundStyle(.tertiary)
                        }
                    }
                    .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(app.name).lineLimit(1)
                        Text(app.package).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    if app.isSystem {
                        Text("System").font(.caption2).foregroundStyle(.secondary)
                    }
                    if pickerTitle == nil { Image(systemName: "arrow.up.forward.app").foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(pickerTitle ?? "Open \(app.name) in an App Window")
        }
        .padding(.vertical, 2)
    }
}

/// Owns one All Apps window per Device: created on first use, hidden (not released) when closed,
/// reused after. The app list is cached by the manager for the session.
final class AllAppsWindowController {
    private var windows: [DeviceID: (window: NSWindow, model: AllAppsModel)] = [:]
    private let manager: DeviceManager
    private let open: (DeviceID, AndroidApp) -> Void

    init(manager: DeviceManager, open: @escaping (DeviceID, AndroidApp) -> Void) {
        self.manager = manager
        self.open = open
    }

    func show(_ device: DeviceRow) {
        let entry = windows[device.id] ?? make(device)
        entry.model.deviceName = device.name
        entry.model.pinned = Set(device.pinnedApps.map(\.package))
        entry.window.title = "Apps on \(device.name)"
        entry.model.focusRequest += 1
        NSApp.activate()
        entry.window.makeKeyAndOrderFront(nil)
        if entry.model.apps.isEmpty, !entry.model.loading { load(entry.model, refresh: false) }
    }

    /// Keeps the stars in step with the config while windows are open.
    func update(_ snapshot: Snapshot) {
        for (id, entry) in windows where entry.window.isVisible {
            guard let device = snapshot.devices.first(where: { $0.id == id }) else { continue }
            let pinned = Set(device.pinnedApps.map(\.package))
            if entry.model.pinned != pinned { entry.model.pinned = pinned }
        }
    }

    private var picker: NSWindow?

    func pick(_ device: DeviceRow, title: String, muted: [String]? = nil,
              save: (([String]) -> Void)? = nil, choose: ((AndroidApp) -> Void)? = nil) {
        picker?.close()
        let entry = make(device, title: title, choose: choose)
        picker = entry.window
        let model = entry.model
        if let muted {
            model.muted = MutedApps(muted)
            model.showSystem = true
            model.save = { [weak model, weak window = entry.window] in
                window?.close()
                if let selection = model?.muted { save?(selection.packages.sorted()) }
            }
        }
        entry.window.title = "\(title) — \(device.name)"
        NSApp.activate()
        entry.window.makeKeyAndOrderFront(nil)
        load(model, refresh: false)
    }

    private func make(_ device: DeviceRow, title: String? = nil, choose: ((AndroidApp) -> Void)? = nil) -> (window: NSWindow, model: AllAppsModel) {
        let model = AllAppsModel(deviceID: device.id, deviceName: device.name)
        let id = device.id
        model.pickerTitle = title
        let view = AllAppsView(
            model: model,
            onOpen: { [weak self] app in
                if model.muted != nil { model.muted?.toggle(app.package) }
                else if let choose {
                    self?.picker?.close()
                    choose(app)
                } else { self?.open(id, app) }
            },
            onPin: { [weak self] app in self?.togglePin(model, app) },
            onRefresh: { [weak self] in self?.load(model, refresh: true) }
        )
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 460, height: 560))
        window.setFrameAutosaveName("DroidbarAllApps")
        if !window.setFrameUsingName("DroidbarAllApps") { window.center() }
        if title == nil { windows[id] = (window, model) }
        return (window, model)
    }

    private func load(_ model: AllAppsModel, refresh: Bool) {
        model.loading = true
        model.error = nil
        Task { [manager] in
            let result = await manager.listApps(model.deviceID, refresh: refresh)
            model.loading = false
            switch result {
            case let .success(apps):
                model.apps = apps
                // Icons follow the list: the names are usable while they are read.
                await manager.loadAppIcons(model.deviceID, packages: apps.map(\.package), refresh: refresh)
                if refresh { AppIconStore.forget(device: model.deviceID) }
                model.iconVersion += 1
            case let .failure(error): model.error = error.description
            }
        }
    }

    private func togglePin(_ model: AllAppsModel, _ app: AndroidApp) {
        // Shown at once; the config follows.
        if model.pinned.contains(app.package) { model.pinned.remove(app.package) } else { model.pinned.insert(app.package) }
        Task { [manager] in await manager.togglePin(model.deviceID, app: app.ref) }
    }
}
