import AppKit
import Combine
import ServiceManagement
import SwiftUI

extension Notification.Name {
    /// Posted with `object: Bool` while the settings window is recording a new
    /// hotkey, so the live hotkey can be suspended and not fire mid-recording.
    static let hotkeyRecordingChanged = Notification.Name("dev.screenshotter.hotkeyRecordingChanged")
}

/// User preferences, stored in `UserDefaults`.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var hotkey: HotkeyCombo { didSet { saveHotkey() } }
    @Published var saveFolderPath: String { didSet { defaults.set(saveFolderPath, forKey: Keys.saveFolder) } }
    /// Also write every capture to the save folder (default: only on request).
    @Published var autoSave: Bool { didSet { defaults.set(autoSave, forKey: Keys.autoSave) } }
    @Published var previewSeconds: Double { didSet { defaults.set(previewSeconds, forKey: Keys.previewSeconds) } }
    @Published var invertScroll: Bool { didSet { defaults.set(invertScroll, forKey: Keys.invertScroll) } }
    @Published var wakeLazyAccessibility: Bool { didSet { defaults.set(wakeLazyAccessibility, forKey: Keys.wakeLazyAccessibility) } }
    @Published var showDebugCandidates: Bool { didSet { defaults.set(showDebugCandidates, forKey: Keys.debug) } }

    private let defaults: UserDefaults

    private enum Keys {
        static let hotkey = "hotkey"
        static let saveFolder = "saveFolder"
        static let autoSave = "autoSave"
        static let previewSeconds = "previewSeconds"
        static let invertScroll = "invertScroll"
        static let wakeLazyAccessibility = "wakeLazyAccessibility"
        static let debug = "showDebugCandidates"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Keys.hotkey), let stored = try? JSONDecoder().decode(HotkeyCombo.self, from: data) {
            hotkey = stored
        } else {
            hotkey = .default
        }
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory()
        saveFolderPath = defaults.string(forKey: Keys.saveFolder) ?? desktop
        autoSave = defaults.bool(forKey: Keys.autoSave)
        previewSeconds = defaults.object(forKey: Keys.previewSeconds) as? Double ?? 5
        invertScroll = defaults.bool(forKey: Keys.invertScroll)
        wakeLazyAccessibility = defaults.object(forKey: Keys.wakeLazyAccessibility) as? Bool ?? true
        showDebugCandidates = defaults.bool(forKey: Keys.debug)
    }

    var saveFolder: URL { URL(fileURLWithPath: (saveFolderPath as NSString).expandingTildeInPath, isDirectory: true) }

    private func saveHotkey() {
        if let data = try? JSONEncoder().encode(hotkey) { defaults.set(data, forKey: Keys.hotkey) }
    }
}

/// Launch at login through `SMAppService`. Only works from a real `.app`.
enum LoginItem {
    static var isAvailable: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Capture") {
                LabeledContent("Hotkey") {
                    HotkeyRecorder(combo: $settings.hotkey)
                }
                Toggle("Reverse scroll direction", isOn: $settings.invertScroll)
                Text("By default, scrolling up grows the selection.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("After capture") {
                LabeledContent("Preview stays for") {
                    HStack {
                        Slider(value: $settings.previewSeconds, in: 2...15, step: 1).frame(width: 150)
                        Text("\(Int(settings.previewSeconds)) s").monospacedDigit().frame(width: 34, alignment: .trailing)
                    }
                }
                LabeledContent("Save folder") {
                    HStack {
                        Text(settings.saveFolder.lastPathComponent)
                            .lineLimit(1).truncationMode(.middle)
                            .help(settings.saveFolderPath)
                        Button("Choose…", action: chooseFolder)
                    }
                }
                Toggle("Also save every capture to this folder", isOn: $settings.autoSave)
            }

            Section("System") {
                Toggle("Launch at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))
                .disabled(!LoginItem.isAvailable)
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                } else if !LoginItem.isAvailable {
                    Text("Available when running the built Screenshotter.app.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Switch on accessibility in Chrome and Electron apps", isOn: $settings.wakeLazyAccessibility)
                Text("These apps describe their buttons and panels only when asked. Turning this off makes selection in them rely on what is visible.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Show all candidates while selecting (debug)", isOn: $settings.showDebugCandidates)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = settings.saveFolder
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            settings.saveFolderPath = url.path
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItem.setEnabled(enabled)
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        launchAtLogin = LoginItem.isEnabled
    }
}

/// A button that records the next key combination pressed.
struct HotkeyRecorder: View {
    @Binding var combo: HotkeyCombo
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button(recording ? "Press a shortcut…" : combo.displayString) {
            if recording { stop() } else { start() }
        }
        .frame(minWidth: 130)
        .onDisappear { stop() }
        .help("Click, then press the new shortcut. Esc cancels.")
    }

    private func start() {
        recording = true
        NotificationCenter.default.post(name: .hotkeyRecordingChanged, object: true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {   // Esc
                stop()
                return nil
            }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            // Shift alone would steal a capital letter from every app.
            guard !modifiers.intersection([.command, .control, .option]).isEmpty else {
                NSSound.beep()
                return nil
            }
            combo = HotkeyCombo(keyCode: UInt32(event.keyCode), cocoaModifiers: modifiers)
            stop()
            return nil
        }
    }

    private func stop() {
        guard recording else { return }
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.post(name: .hotkeyRecordingChanged, object: false)
    }
}
