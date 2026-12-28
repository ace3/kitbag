import AppKit
import SwiftUI

/// Keys that do something in every app, as the user set them.
@Observable
final class GlobalShortcut {
    /// Why it doesn't work.
    private(set) var problem: String?
    @ObservationIgnored var action: () -> Void = {}
    @ObservationIgnored private let id: UInt32
    @ObservationIgnored private let key: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private lazy var center = HotKeyCenter(id: id) { [weak self] in self?.action() }

    /// `id` tells it apart from the others, and `key` is the setting.
    init(id: UInt32, key: String, defaults: UserDefaults) { (self.id, self.key, self.defaults) = (id, key, defaults) }

    var hotKey: HotKey? {
        get {
            access(keyPath: \.hotKey)
            return defaults.string(forKey: key).flatMap(HotKey.init(saved:))
        }
        set {
            withMutation(keyPath: \.hotKey) { defaults.set(newValue?.saved, forKey: key) }
            start()
        }
    }

    func start() {
        let key = hotKey
        problem = center.use(key) ? nil : "macOS doesn’t allow \(key?.text ?? "it"). Something else may use it already."
    }

    /// While new keys are being typed, the old ones must reach the settings.
    func pause() { _ = center.use(nil) }
}

struct HotKeyField: View {
    let shortcut: GlobalShortcut
    @ViewState private var isRecording = false
    @ViewState private var isRefused = false
    @ViewState private var monitor: Any?

    var body: some View {
        HStack {
            if isRefused { Text("Use two of ⌃ ⌥ ⇧ ⌘ with a key").font(.caption).foregroundStyle(.secondary) }
            Button(isRecording ? "Press keys…" : shortcut.hotKey?.text ?? "Set Shortcut…") { isRecording ? stop() : record() }
                .accessibilityLabel(isRecording ? "Press the new keys" : "Shortcut: \(shortcut.hotKey?.text ?? "none")")
            if shortcut.hotKey != nil, !isRecording { Button("Remove") { shortcut.hotKey = nil } }
        }
        .onDisappear { if isRecording { stop() } }
    }

    private func record() {
        (isRecording, isRefused) = (true, false)
        shortcut.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop() } else if let key = HotKey(event) { stop(); shortcut.hotKey = key } else { isRefused = true }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        (monitor, isRecording, isRefused) = (nil, false, false)
        shortcut.start()
    }
}
