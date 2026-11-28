import AppKit
import SwiftUI

/// The settings window: everything in ~/.config/whisper-ptt/mac.json, so nobody has to type
/// JSON. Each change is checked, then saved at once (Config.save: private, never half
/// written, keeping every setting it does not show). The app reads its settings when it
/// starts, so closing the window after a change restarts it, once no dictation is running.
@MainActor
final class SettingsModel: ObservableObject {
    // The keys offered, in this order, with the menu's names for them.
    static let keyChoices = ["alt_r", "cmd_r", "ctrl_r", "shift_r", "alt_l", "cmd_l", "ctrl_l"]

    @Published var server = "" { didSet { edited("server", server) } }
    @Published var token = "" { didSet { edited("token", token) } }
    @Published var showToken = false
    @Published var keys: Set<String> = ["alt_r"] { didSet { edited("key", nil) } }
    @Published var language = "" { didSet { edited("language", language) } }
    @Published var initialPrompt = "" { didSet { edited("initial_prompt", initialPrompt) } }
    @Published var minDuration = 0.35 { didSet { edited("min_duration", minDuration) } }
    @Published var trailingSpace = true { didSet { edited("trailing_space", trailingSpace) } }
    @Published var restoreClipboard = true { didSet { edited("restore_clipboard", restoreClipboard) } }
    @Published var sounds = true { didSet { edited("sounds", sounds) } }
    @Published var shortEntryMinWords = 4 { didSet { edited("short_entry_min_words", shortEntryMinWords) } }
    @Published var fallback = true { didSet { edited("fallback", fallback) } }
    @Published var keepLoadedMinutes = 10 { didSet { edited("fallback_keep_loaded", Double(keepLoadedMinutes * 60)) } }
    @Published var connectTimeout = 1.5 { didSet { edited("connect_timeout", connectTimeout) } }
    @Published var transcribeTimeout = 120.0 { didSet { edited("transcribe_timeout", transcribeTimeout) } }
    @Published var historySize = 200 { didSet { edited("history_size", historySize) } }

    @Published private(set) var serverProblem: String?
    @Published private(set) var tokenProblem: String?
    @Published private(set) var keyProblem: String?
    @Published private(set) var saveProblem: String?
    @Published private(set) var connection: String?
    @Published private(set) var checking = false
    @Published private(set) var confirmingClear = false
    @Published var tab = "desktop"
    /// Something was saved since the window opened: the app restarts when it closes.
    private(set) var changed = false

    private var loading = true
    private var pending: [String: Any] = [:]
    private var saveTask: Task<Void, Never>?
    private let url: URL
    private var control = ""

    init(url: URL = Config.url) {
        self.url = url
        let json = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        load(json ?? [:])
    }

    /// For the screenshots: settings as given, saved nowhere.
    init(preview json: [String: Any]) {
        url = URL(fileURLWithPath: "/dev/null")
        load(json)
    }

    private func load(_ json: [String: Any]) {
        loading = true
        defer { loading = false }
        let (cfg, _) = Config.parse(json)
        server = cfg.server
        token = cfg.token
        control = cfg.control
        keys = Set(cfg.keys.filter { Self.keyChoices.contains($0) })
        if keys.isEmpty { keys = ["alt_r"] }
        language = cfg.language
        initialPrompt = cfg.initialPrompt
        minDuration = cfg.minDuration
        trailingSpace = cfg.trailingSpace
        restoreClipboard = cfg.restoreClipboard
        sounds = cfg.sounds
        shortEntryMinWords = cfg.shortEntryMinWords
        fallback = cfg.fallback
        keepLoadedMinutes = Int((cfg.fallbackKeepLoaded / 60).rounded())
        connectTimeout = cfg.connectTimeout
        transcribeTimeout = cfg.transcribeTimeout
        historySize = cfg.historySize
        serverProblem = Self.checkServer(server)
        tokenProblem = token.isEmpty ? "Copy it from the desktop: Whisper Settings, More, Token" : nil
    }

    static func checkServer(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme ?? ""), url.host != nil else {
            return "An address such as http://100.101.102.103:8765 (the desktop's Tailscale address)"
        }
        return nil
    }

    /// A field changed: checked, then saved shortly after the last change (typing).
    private func edited(_ name: String, _ value: Any?) {
        guard !loading else { return }
        switch name {
        case "server":
            serverProblem = Self.checkServer(server)
            guard serverProblem == nil else { return }
            pending[name] = server.trimmingCharacters(in: .whitespaces)
        case "token":
            let trimmed = token.trimmingCharacters(in: .whitespaces)
            tokenProblem = trimmed.isEmpty ? "The desktop refuses dictations without it" : nil
            guard tokenProblem == nil else { return }
            pending[name] = trimmed
        case "key":
            guard !keys.isEmpty else {
                keyProblem = "Choose at least one key"
                return
            }
            keyProblem = nil
            let chosen = Self.keyChoices.filter { keys.contains($0) }
            // One key is written as a name, so an older Terminal client still reads it.
            pending[name] = chosen.count == 1 ? chosen[0] as Any : chosen as Any
        default:
            pending[name] = value
        }
        connection = nil
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    func flush() {
        guard !pending.isEmpty else { return }
        do {
            try Config.save(pending, to: url)
            pending = [:]
            changed = true
            saveProblem = nil
        } catch {
            saveProblem = error.localizedDescription
        }
    }

    /// Asks the desktop, with the address and token as they are now in the window.
    func checkConnection() {
        flush()
        var cfg = Config()
        cfg.server = server.trimmingCharacters(in: .whitespaces)
        cfg.token = token.trimmingCharacters(in: .whitespaces)
        cfg.control = control
        guard serverProblem == nil, tokenProblem == nil, let desktop = Desktop(cfg) else {
            connection = "Add the address and the token first"
            return
        }
        checking = true
        connection = nil
        Task {
            defer { checking = false }
            if let name = try? await desktop.health(timeout: 4) {
                connection = "Connected: Whisper is on at \(name)"
            } else if let power = try? await desktop.state(timeout: 4) {
                connection = "Reached \(power.host); Whisper is \(power.active ? "starting" : "off") there"
            } else {
                connection = "No answer. Is the desktop awake and on Tailscale, and is the token right?"
            }
        }
    }

    /// Two clicks, as in the menu: the first only asks.
    func clearHistory(_ dictation: Dictation) {
        guard confirmingClear else {
            confirmingClear = true
            Task {
                try? await Task.sleep(for: .seconds(4))
                confirmingClear = false
            }
            return
        }
        confirmingClear = false
        dictation.clearHistoryNow()
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @EnvironmentObject private var d: Dictation

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $model.tab) {
                desktop.tabItem { Label("Desktop", systemImage: "desktopcomputer") }.tag("desktop")
                dictation.tabItem { Label("Dictation", systemImage: "keyboard") }.tag("dictation")
                pasting.tabItem { Label("Pasting", systemImage: "doc.on.clipboard") }.tag("pasting")
                history.tabItem { Label("History", systemImage: "clock.arrow.circlepath") }.tag("history")
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            HStack(spacing: 6) {
                if let problem = model.saveProblem {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(problem)
                } else {
                    Text("Changes are saved as you make them. Whisper PTT restarts to use them when you close this window.")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        }
        .frame(width: 540, height: 560)
    }

    private var desktop: some View {
        Form {
            Section {
                TextField("Address", text: $model.server, prompt: Text("http://100.101.102.103:8765"))
                note(model.serverProblem)
                HStack {
                    if model.showToken {
                        TextField("Token", text: $model.token)
                    } else {
                        SecureField("Token", text: $model.token)
                    }
                    Button(model.showToken ? "Hide" : "Show") { model.showToken.toggle() }
                        .buttonStyle(.borderless)
                }
                note(model.tokenProblem)
                HStack(spacing: 8) {
                    Button("Check Connection") { model.checkConnection() }
                        .disabled(model.checking)
                    if model.checking { ProgressView().controlSize(.small) }
                    if let connection = model.connection {
                        Text(connection).font(.callout).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Desktop")
            } footer: {
                Text("The desktop transcribes over Tailscale. Its Whisper Settings window has the token (More, Token).")
            }
            Section {
                Toggle("Transcribe on this Mac", isOn: $model.fallback)
                Stepper(value: $model.keepLoadedMinutes, in: 0...120) {
                    LabeledContent("Keep its model loaded", value: model.keepLoadedMinutes == 0 ? "always" : "\(model.keepLoadedMinutes) min")
                }
                .disabled(!model.fallback)
                Stepper(value: $model.connectTimeout, in: 0.5...10, step: 0.5) {
                    LabeledContent("Wait for the desktop", value: String(format: "%.1f s", model.connectTimeout))
                }
                Stepper(value: $model.transcribeTimeout, in: 10...600, step: 10) {
                    LabeledContent("Longest wait for the text", value: "\(Int(model.transcribeTimeout)) s")
                }
            } header: {
                Text("When the Desktop Is Away")
            } footer: {
                Text("This Mac transcribes without cleanup while the desktop is asleep or Whisper is off there.")
            }
        }
        .formStyle(.grouped)
    }

    private var dictation: some View {
        Form {
            Section {
                ForEach(SettingsModel.keyChoices, id: \.self) { name in
                    Toggle(TriggerKey.named(name)?.label.capitalizedFirst ?? name, isOn: Binding(
                        get: { model.keys.contains(name) },
                        set: { on in
                            if on { model.keys.insert(name) } else { model.keys.remove(name) }
                        }))
                }
                note(model.keyProblem)
            } header: {
                Text("Dictation Keys")
            } footer: {
                Text("Hold any of these to talk. Pressing another key or clicking while one is held cancels the dictation, so the key still works for shortcuts.")
            }
            Section("Speech") {
                TextField("Language", text: $model.language, prompt: Text("en"))
                TextField("Names and words to spell right", text: $model.initialPrompt)
                Stepper(value: $model.minDuration, in: 0.1...2, step: 0.05) {
                    LabeledContent("Shortest press that records", value: String(format: "%.2f s", model.minDuration))
                }
            }
        }
        .formStyle(.grouped)
    }

    private var pasting: some View {
        Form {
            Section {
                Toggle("Space after each dictation", isOn: $model.trailingSpace)
                Toggle("Put the clipboard back after pasting", isOn: $model.restoreClipboard)
                Toggle("Sounds", isOn: $model.sounds)
                Stepper(value: $model.shortEntryMinWords, in: 0...20) {
                    LabeledContent("No full stop below", value: model.shortEntryMinWords == 0 ? "never dropped" : "\(model.shortEntryMinWords) words")
                }
            } header: {
                Text("Pasting")
            } footer: {
                Text("Short entries, such as a name in a form field, are pasted without a full stop.")
            }
        }
        .formStyle(.grouped)
    }

    private var history: some View {
        Form {
            Section {
                Stepper(value: $model.historySize, in: 0...2000, step: 10) {
                    LabeledContent("Dictations kept", value: model.historySize == 0 ? "none" : "\(model.historySize)")
                }
                Button(model.confirmingClear ? "Click Again to Delete Every Dictation" : "Clear Dictation History…") {
                    model.clearHistory(d)
                }
                .foregroundStyle(model.confirmingClear ? Color.red : Color.accentColor)
            } header: {
                Text("Dictation History")
            } footer: {
                Text("Kept on this Mac only, for copying a dictation again from the menu. 0 keeps none.")
            }
            Section {
                Button("Open the Settings File") { NSWorkspace.shared.open(Config.url) }
            } footer: {
                Text("mac.json, shared with the Terminal client. Rarer settings live only there.")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func note(_ text: String?) -> some View {
        if let text {
            Text(text).font(.callout).foregroundStyle(.orange)
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

@MainActor
enum SettingsWindow {
    private static var window: NSWindow?
    private static var model: SettingsModel?
    private static let closer = Closer()

    static func show(_ dictation: Dictation) {
        if window == nil {
            let model = SettingsModel()
            let window = NSWindow(contentViewController: NSHostingController(
                rootView: SettingsView(model: model).environmentObject(dictation)))
            window.title = "Whisper PTT Settings"
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            window.delegate = closer
            window.center()
            self.window = window
            self.model = model
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// Saves what is still waiting, and restarts the app if anything changed.
    fileprivate static func closed() {
        model?.flush()
        let changed = model?.changed ?? false
        window = nil
        model = nil
        if changed { Dictation.shared.relaunchWhenIdle() }
    }

    private final class Closer: NSObject, NSWindowDelegate {
        func windowWillClose(_ notification: Notification) {
            MainActor.assumeIsolated { SettingsWindow.closed() }
        }
    }
}
