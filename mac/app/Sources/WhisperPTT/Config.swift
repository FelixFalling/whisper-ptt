import Foundation

/// Settings in ~/.config/whisper-ptt/mac.json, the same file the Terminal client
/// (mac/whisper-ptt-mac.py) reads. The menu's switches live in UserDefaults instead, so
/// flipping them never rewrites this file.
struct Config {
    var server = ""
    var control = ""                // the desktop's remote switch; empty: one port above `server`
    var token = ""
    // "key" in mac.json: one key name, or a list of them; holding any one dictates.
    var keys = ["alt_r"]
    var keyProblem: String?         // "key" is there but neither a name nor a list of names
    var minDuration = 0.35          // shorter presses are ignored
    var language = "en"
    var initialPrompt = ""
    var trailingSpace = true
    var fallback = true             // transcribe on this Mac when the desktop is away
    var fallbackModel = "mlx-community/whisper-large-v3-turbo"
    var fallbackPython = "~/.local/share/whisper-ptt-mac/venv/bin/python"   // mac/install.sh makes it
    // The fallback's model stays in memory this long after its last use, then its helper
    // is stopped and the memory (about 1.6 GB) is free again. 0 keeps it for good.
    var fallbackKeepLoaded = 600.0
    var shortEntryMinWords = 4      // the fallback drops the full stop of shorter entries, as the desktop does
    var connectTimeout = 1.5        // how long to wait for the desktop before falling back
    // The Terminal client waits 30 s. A long dictation with cleanup can take longer on the
    // desktop, and giving up early would type it from this Mac without cleanup.
    var transcribeTimeout = 120.0
    var sounds = true
    var restoreClipboard = true     // put back what was on the clipboard after pasting
    // How many dictations the history keeps (History.url), for copying one again from the
    // menu. 0 keeps none and deletes the file.
    var historySize = 200

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/whisper-ptt/mac.json")

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// The settings, and why the desktop cannot be used with them (nil when it can).
    static func load() -> (Config, problem: String?) {
        guard let data = try? Data(contentsOf: url) else {
            return (Config(), "Add the desktop's address and token in Settings")
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return (Config(), "mac.json is not valid JSON: fix it in the settings file")
        }
        return parse(json)
    }

    /// The settings in mac.json's form (the settings window reads them this way too).
    static func parse(_ json: [String: Any]) -> (Config, problem: String?) {
        var cfg = Config()
        func read<T>(_ key: String, _ value: inout T) {
            if let found = json[key] as? T { value = found }
        }
        read("server", &cfg.server)
        read("control", &cfg.control)
        read("token", &cfg.token)
        if let one = json["key"] as? String {
            cfg.keys = [one]
        } else if let many = json["key"] as? [String], !many.isEmpty {
            cfg.keys = many
        } else if json["key"] != nil {
            // Said, not silently replaced by right Option: [], a number or a list with a
            // number in it used to fall back without a word, and --check said ok.
            cfg.keyProblem = "\"key\" in mac.json must be a key name or a list of key names"
        }
        read("min_duration", &cfg.minDuration)
        read("language", &cfg.language)
        read("initial_prompt", &cfg.initialPrompt)
        read("trailing_space", &cfg.trailingSpace)
        read("fallback", &cfg.fallback)
        read("fallback_model", &cfg.fallbackModel)
        read("fallback_python", &cfg.fallbackPython)
        read("fallback_keep_loaded", &cfg.fallbackKeepLoaded)
        read("short_entry_min_words", &cfg.shortEntryMinWords)
        read("connect_timeout", &cfg.connectTimeout)
        read("transcribe_timeout", &cfg.transcribeTimeout)
        read("sounds", &cfg.sounds)
        read("restore_clipboard", &cfg.restoreClipboard)
        read("history_size", &cfg.historySize)

        if cfg.server.isEmpty || cfg.server.contains("YOUR-DESKTOP") || URL(string: cfg.server)?.host == nil {
            return (cfg, "Add the desktop's address in Settings")
        }
        if cfg.token.isEmpty || cfg.token.hasPrefix("REPLACE_") {
            return (cfg, "Add the desktop's token in Settings")
        }
        if cfg.controlURL == nil {
            return (cfg, "\"control\" in mac.json is not an address")
        }
        return (cfg, nil)
    }

    /// Writes these settings into mac.json, keeping everything else in it; NSNull removes
    /// a setting. Private (the token is in it) and never half written: a temporary file is
    /// renamed over the old one. A file that is not valid JSON is left for fixing by hand.
    static func save(_ changes: [String: Any], to url: URL = Config.url) throws {
        let fm = FileManager.default
        var json: [String: Any] = [:]
        if fm.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url),
                  let existing = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw Failure("mac.json is not valid JSON, so nothing was saved. Fix it in the settings file.")
            }
            json = existing
        }
        for (name, value) in changes {
            if value is NSNull { json.removeValue(forKey: name) } else { json[name] = value }
        }
        guard JSONSerialization.isValidJSONObject(json) else { throw Failure("A setting could not be saved") }
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        let folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = folder.appendingPathComponent(".mac.json.new")
        guard fm.createFile(atPath: temporary.path, contents: data + Data("\n".utf8),
                            attributes: [.posixPermissions: 0o600]) else {
            throw Failure("The settings could not be written")
        }
        guard rename(temporary.path, url.path) == 0 else {
            try? fm.removeItem(at: temporary)
            throw Failure("The settings could not be saved")
        }
    }

    /// Where the desktop's remote switch listens: `control` when set, otherwise the same
    /// address as `server`, one port up (8766 beside 8765).
    var controlURL: URL? {
        if !control.isEmpty {
            let url = URL(string: control)
            return url?.host == nil ? nil : url
        }
        guard var parts = URLComponents(string: server), parts.host != nil else { return nil }
        parts.port = (parts.port ?? (parts.scheme == "https" ? 443 : 80)) + 1
        parts.path = ""
        return parts.url
    }

    var fallbackPythonPath: String { (fallbackPython as NSString).expandingTildeInPath }
}

/// The modifier key held to dictate, by its name in mac.json (pynput's names, which the
/// Terminal client used). `flag` is the key's own bit in CGEventFlags, which tells the left
/// and right keys apart.
struct TriggerKey {
    let keyCode: Int64
    let flag: UInt64
    let label: String
    /// The flag of the whole family (Option for right Option), which every event carries
    /// while any key of it is held, also events that lack the left/right bits.
    var family: UInt64 {
        switch keyCode {
        case 58, 61: return 0x80000         // Option
        case 54, 55: return 0x100000        // Command
        case 59, 62: return 0x40000         // Control
        default: return 0x20000             // Shift
        }
    }

    static func named(_ name: String) -> TriggerKey? {
        switch name {
        case "alt_r": return TriggerKey(keyCode: 61, flag: 0x40, label: "right ⌥ Option")
        case "alt", "alt_l": return TriggerKey(keyCode: 58, flag: 0x20, label: "left ⌥ Option")
        case "cmd_r": return TriggerKey(keyCode: 54, flag: 0x10, label: "right ⌘ Command")
        case "cmd", "cmd_l": return TriggerKey(keyCode: 55, flag: 0x08, label: "left ⌘ Command")
        case "ctrl_r": return TriggerKey(keyCode: 62, flag: 0x2000, label: "right ⌃ Control")
        case "ctrl", "ctrl_l": return TriggerKey(keyCode: 59, flag: 0x01, label: "left ⌃ Control")
        case "shift_r": return TriggerKey(keyCode: 60, flag: 0x04, label: "right ⇧ Shift")
        case "shift", "shift_l": return TriggerKey(keyCode: 56, flag: 0x02, label: "left ⇧ Shift")
        default: return nil
        }
    }

    /// "right ⌥ Option or right ⌘ Command", for the menu and the welcome window.
    static func describe(_ keys: [TriggerKey]) -> String {
        keys.map(\.label).joined(separator: " or ")
    }
}
