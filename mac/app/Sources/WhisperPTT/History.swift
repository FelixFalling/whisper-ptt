import Foundation

/// Every dictation's text, newest last, one JSON object per line as on the desktop:
/// {"at": unix time, "text": ..., "typed": false when it could not be pasted}. Kept in
/// ~/Library/Application Support/Whisper PTT/history.jsonl, readable by this user only, at
/// most `keep` entries; 0 keeps none and deletes the file. The log never has the text.
struct History {
    struct Entry: Identifiable, Equatable {
        /// The line itself (with a count for repeats): unlike its position, it stays the
        /// same when a newer dictation is added, so "Copied" stays on the row clicked.
        let id: String
        let at: Date
        let text: String
        let typed: Bool
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Whisper PTT/history.jsonl")

    let keep: Int
    var url = History.url

    /// False when nothing was written. A file that exists but cannot be read is left as it
    /// is: written over, it would have lost every older entry.
    @discardableResult
    func add(_ text: String, typed: Bool) -> Bool {
        guard keep > 0, !text.isEmpty else { return false }
        let entry: [String: Any] = ["at": Int(Date().timeIntervalSince1970), "text": text, "typed": typed]
        guard let data = try? JSONSerialization.data(withJSONObject: entry),
              let line = String(data: data, encoding: .utf8) else { return false }
        guard let existing = lines() else {
            Log.write("the dictation history could not be read, so it was left as it is")
            return false
        }
        return write(Array((existing + [line]).suffix(keep)))
    }

    /// The newest `count` entries, newest first. Lines that do not parse are skipped.
    func recent(_ count: Int) -> [Entry] {
        var entries: [Entry] = []
        var seen: [String: Int] = [:]
        for line in (lines() ?? []).reversed() {
            guard entries.count < count else { break }
            guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let text = json["text"] as? String, !text.isEmpty else { continue }
            let at = (json["at"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? .distantPast
            let repeats = seen[line, default: 0]
            seen[line] = repeats + 1
            entries.append(Entry(id: "\(repeats)#\(line)", at: at, text: text, typed: json["typed"] as? Bool ?? true))
        }
        return entries
    }

    @discardableResult
    func clear() -> Bool {
        write([])
    }

    /// At launch: a lowered history_size takes effect at once, and 0 deletes the file.
    func enforce() {
        if keep <= 0 {
            try? FileManager.default.removeItem(at: url)
            return
        }
        if let all = lines(), all.count > keep { write(Array(all.suffix(keep))) }
    }

    /// The lines; [] when there is no file yet, nil when there is one that cannot be read.
    /// Bytes that are not UTF-8 (a hand edit) are replaced rather than losing the file.
    private func lines() -> [String]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// Written to a private temporary file, then renamed over the old one: never readable
    /// by anyone else, and never half written.
    @discardableResult
    private func write(_ lines: [String]) -> Bool {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        let temporary = folder.appendingPathComponent(".history.jsonl.new")
        guard fm.createFile(atPath: temporary.path, contents: Data(text.utf8),
                            attributes: [.posixPermissions: 0o600]) else {
            Log.write("could not write the dictation history")
            return false
        }
        if rename(temporary.path, url.path) != 0 {
            Log.write("could not save the dictation history")
            try? fm.removeItem(at: temporary)
            return false
        }
        return true
    }
}
