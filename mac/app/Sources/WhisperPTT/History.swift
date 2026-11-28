import Foundation

/// Every dictation's text, newest last, one JSON object per line as on the desktop:
/// {"at": unix time, "text": ..., "typed": false when it could not be pasted}. Kept in
/// ~/Library/Application Support/Whisper PTT/history.jsonl, readable by this user only, at
/// most `keep` entries; 0 keeps none and deletes the file. The log never has the text.
struct History {
    struct Entry: Identifiable, Equatable {
        let id: Int                 // its line, so a list can tell entries apart
        let at: Date
        let text: String
        let typed: Bool
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Whisper PTT/history.jsonl")

    let keep: Int
    var url = History.url

    func add(_ text: String, typed: Bool) {
        guard keep > 0, !text.isEmpty else { return }
        let entry: [String: Any] = ["at": Int(Date().timeIntervalSince1970), "text": text, "typed": typed]
        guard let data = try? JSONSerialization.data(withJSONObject: entry),
              let line = String(data: data, encoding: .utf8) else { return }
        write(Array((lines() + [line]).suffix(keep)))
    }

    /// The newest `count` entries, newest first. Lines that do not parse are skipped.
    func recent(_ count: Int) -> [Entry] {
        var entries: [Entry] = []
        for (index, line) in lines().enumerated().reversed() {
            guard entries.count < count else { break }
            guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let text = json["text"] as? String, !text.isEmpty else { continue }
            let at = (json["at"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? .distantPast
            entries.append(Entry(id: index, at: at, text: text, typed: json["typed"] as? Bool ?? true))
        }
        return entries
    }

    func clear() {
        write([])
    }

    /// At launch: a lowered history_size takes effect at once, and 0 deletes the file.
    func enforce() {
        if keep <= 0 {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let all = lines()
        if all.count > keep { write(Array(all.suffix(keep))) }
    }

    private func lines() -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    /// Written to a private temporary file, then renamed over the old one: never readable
    /// by anyone else, and never half written.
    private func write(_ lines: [String]) {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        let temporary = folder.appendingPathComponent(".history.jsonl.new")
        guard fm.createFile(atPath: temporary.path, contents: Data(text.utf8),
                            attributes: [.posixPermissions: 0o600]) else {
            Log.write("could not write the dictation history")
            return
        }
        if rename(temporary.path, url.path) != 0 {
            Log.write("could not save the dictation history")
            try? fm.removeItem(at: temporary)
        }
    }
}
