import AppKit
import DroidbarCore
import SwiftUI

/// The Pair window's state.
@Observable
final class PairModel {
    var ip = ""
    var port = ""
    var code = ""
    var deviceID: DeviceID?
    var working = false
    var status: String?
    var isError = false
}

struct PairView: View {
    @Bindable var model: PairModel
    let onPair: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("On the Device, open Developer options › Wireless debugging › Pair device with pairing code, and keep that dialog open.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("IP address", text: $model.ip, prompt: Text("Device IP"))
                TextField("Pairing port", text: $model.port, prompt: Text("e.g. 37123"))
                TextField("Pairing code", text: $model.code, prompt: Text("6 digits"))
            }
            .disabled(model.working)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if model.working { ProgressView().controlSize(.small) }
                if let status = model.status {
                    Text(status)
                        .foregroundStyle(model.isError ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 20)
            HStack {
                Spacer()
                Button("Close", action: onClose).keyboardShortcut(.cancelAction)
                Button("Pair", action: onPair).keyboardShortcut(.defaultAction).disabled(model.working)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

/// Owns the Pair window: created on first use, hidden (not released) when closed, reused after.
final class PairWindowController {
    private var window: NSWindow?
    private let model = PairModel()
    private let pairAction: (PairRequest, DeviceID?) async -> PairResult

    init(pair: @escaping (PairRequest, DeviceID?) async -> PairResult) {
        pairAction = pair
    }

    func show(deviceID: DeviceID?, name: String, ip: String?) {
        if !model.working {
            model.deviceID = deviceID
            model.ip = ip ?? ""
            model.port = ""
            model.code = ""
            model.status = nil
            model.isError = false
        }
        let window = window ?? makeWindow()
        window.title = name.isEmpty ? "Pair Device" : "Pair \(name)"
        // A menu-bar-only app is not active; without this the window opens behind others.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let view = PairView(model: model, onPair: { [weak self] in self?.pair() }, onClose: { [weak self] in self?.window?.close() })
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        // Kept by this controller and reused; AppKit must not release it on close.
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        return window
    }

    private func pair() {
        switch PairRequest.validate(ip: model.ip, port: model.port, code: model.code) {
        case let .failure(error):
            model.status = error.description
            model.isError = true
        case let .success(request):
            model.working = true
            model.isError = false
            model.status = "Pairing, then connecting…"
            let deviceID = model.deviceID
            Task {
                let result = await pairAction(request, deviceID)
                model.working = false
                model.status = result.message
                model.isError = !result.outcome.isPaired
                if result.outcome.isPaired { model.code = "" }
            }
        }
    }
}
