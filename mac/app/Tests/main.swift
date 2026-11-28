// Checks for the trigger keys and the dictation history, run on the Mac by Tests/run.sh,
// which compiles this file with the app's own KeyWatcher.swift, Config.swift and
// History.swift. Synthetic key events only reach the watcher directly; nothing is typed.
import CoreGraphics
import Foundation

enum Log { static func write(_ message: String) {} }

var failures = 0
func check(_ condition: Bool, _ what: String) {
    print((condition ? "  ok    " : "  FAIL  ") + what)
    if !condition { failures += 1 }
}

// macOS's flags for a held modifier: the generic bit plus the key's own left/right bit.
let option: UInt64 = 0x80000, command: UInt64 = 0x100000, shift: UInt64 = 0x20000
func flagsChanged(_ keyCode: Int64, _ flags: UInt64) -> CGEvent {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true)!
    event.type = .flagsChanged
    event.flags = CGEventFlags(rawValue: flags)
    return event
}
func keyDown(_ keyCode: Int64) -> CGEvent {
    CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true)!
}

print("trigger keys")
let rightOption = TriggerKey.named("alt_r")!, rightCommand = TriggerKey.named("cmd_r")!
check(TriggerKey.describe([rightOption, rightCommand]) == "right ⌥ Option or right ⌘ Command", "the menu names every key")

var events: [KeyWatcher.Event] = []
let one = KeyWatcher(keys: [rightOption])
one.onEvent = { events.append($0) }
one.handle(.flagsChanged, flagsChanged(61, option | 0x40))
one.handle(.keyDown, keyDown(0))                            // "a" while held: an accent, say
one.handle(.flagsChanged, flagsChanged(61, 0))
check(events == [.down, .otherKey, .up], "one key: down, another key, up (got \(events))")

events = []
let two = KeyWatcher(keys: [rightOption, rightCommand])
two.onEvent = { events.append($0) }
two.handle(.flagsChanged, flagsChanged(61, option | 0x40))                     // right Option
two.handle(.flagsChanged, flagsChanged(54, option | 0x40 | command | 0x10))    // + right Command
two.handle(.flagsChanged, flagsChanged(61, command | 0x10))                    // Option let go
check(events == [.down], "a second trigger is not another key, and letting go of one does not end it (got \(events))")
two.handle(.flagsChanged, flagsChanged(54, 0))
check(events == [.down, .up], "the dictation ends when the last trigger is let go (got \(events))")

events = []
two.handle(.flagsChanged, flagsChanged(61, option | 0x40))
two.handle(.flagsChanged, flagsChanged(56, option | 0x40 | shift | 0x02))      // left Shift: not a trigger
check(events == [.down, .otherKey], "another modifier still counts as another key (got \(events))")
two.handle(.flagsChanged, flagsChanged(56, 0))                                 // its release was missed
check(events == [.down, .otherKey, .up], "a release the tap missed is caught up from the flags (got \(events))")

events = []
two.handle(.flagsChanged, flagsChanged(61, option | 0x40))
two.handle(.flagsChanged, flagsChanged(56, option | shift | 0x02))      // left Shift; no left/right bit for Option
check(events == [.down, .otherKey], "an event without the left/right bits does not end the dictation (got \(events))")
two.handle(.flagsChanged, flagsChanged(61, shift | 0x02))
check(events == [.down, .otherKey, .up], "the trigger's own release still ends it (got \(events))")
two.handle(.flagsChanged, flagsChanged(56, 0))

events = []
two.handle(.flagsChanged, flagsChanged(54, command | 0x10))
two.handle(.leftMouseDown, CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                   mouseCursorPosition: .zero, mouseButton: .left)!)
check(events == [.down, .otherKey], "a click with the trigger held (Cmd-click) cancels (got \(events))")
two.handle(.flagsChanged, flagsChanged(54, 0))

print("history")
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wptt-history-\(getpid())")
var history = History(keep: 3)
history.url = folder.appendingPathComponent("history.jsonl")
for text in ["one", "two", "three", "four"] { history.add(text, typed: text != "two") }
let kept = history.recent(10)
check(kept.map(\.text) == ["four", "three", "two"], "keeps the newest, newest first (got \(kept.map(\.text)))")
check(kept.first(where: { $0.text == "two" })?.typed == false, "remembers text that was not pasted")
let mode = (try? FileManager.default.attributesOfItem(atPath: history.url.path)[.posixPermissions] as? Int) ?? -1
check(mode == 0o600, "the file is readable by this user only (got \(String(mode, radix: 8)))")
let folderMode = (try? FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int) ?? -1
check(folderMode == 0o700, "and so is its folder (got \(String(folderMode, radix: 8)))")
History(keep: 2, url: history.url).enforce()
check(history.recent(10).map(\.text) == ["four", "three"], "a lowered size takes effect at launch")
history.clear()
check(history.recent(10).isEmpty, "Clear History empties it")
for text in ["same", "same"] { history.add(text, typed: true) }
let ids = history.recent(10).map(\.id)
check(Set(ids).count == ids.count, "a dictation said twice still gets two rows")
let before = history.recent(10).first!.id
history.add("newer", typed: true)
check(history.recent(10).contains { $0.id == before }, "a row keeps its id when a newer one is added")

try! Data([0x7b, 0xff, 0xfe, 0x7d, 0x0a] + Array("{\"at\": 1, \"text\": \"kept\", \"typed\": true}\n".utf8)).write(to: history.url)
history.add("after", typed: true)
check(history.recent(10).map(\.text) == ["after", "kept"], "bytes that are not UTF-8 do not cost the other entries")
chmod(history.url.path, 0o000)
check(!history.add("lost?", typed: true), "a history that cannot be read is not written over")
chmod(history.url.path, 0o600)
check(history.recent(10).map(\.text) == ["after", "kept"], "and keeps every entry")

History(keep: 0, url: history.url).enforce()
check(!FileManager.default.fileExists(atPath: history.url.path), "0 deletes the file")
try? FileManager.default.removeItem(at: folder)

print("settings file")
let settingsFolder = FileManager.default.temporaryDirectory.appendingPathComponent("wptt-settings-\(getpid())")
let settingsURL = settingsFolder.appendingPathComponent("mac.json")
do {
    try Config.save(["server": "http://100.1.2.3:8765", "token": "t"], to: settingsURL)
    try Config.save(["key": ["alt_r", "cmd_r"], "sounds": false, "server": NSNull()], to: settingsURL)
    let saved = (try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL))) as! [String: Any]
    check(saved["token"] as? String == "t", "a change keeps the other settings (the token)")
    check(saved["server"] == nil && saved["sounds"] as? Bool == false, "a change is saved, and NSNull removes a setting")
    let mode = (try FileManager.default.attributesOfItem(atPath: settingsURL.path)[.posixPermissions] as? Int) ?? -1
    check(mode == 0o600, "mac.json is readable by this user only (got \(String(mode, radix: 8)))")
    let (parsed, problem) = Config.parse(saved)
    check(parsed.keys == ["alt_r", "cmd_r"] && problem == "Add the desktop's address in Settings",
          "it reads back, and a missing address points at Settings (got \(problem ?? "none"))")
    try "{\"token\": \"t\"".write(to: settingsURL, atomically: true, encoding: .utf8)
    var refused = false
    do { try Config.save(["sounds": true], to: settingsURL) } catch { refused = true }
    let afterRefusal = try String(contentsOf: settingsURL, encoding: .utf8)
    check(refused && afterRefusal == "{\"token\": \"t\"", "a damaged mac.json is left for fixing by hand")
} catch {
    check(false, "saving settings threw: \(error)")
}
try? FileManager.default.removeItem(at: settingsFolder)

print(failures == 0 ? "\nall passed" : "\n\(failures) failed")
exit(failures == 0 ? 0 : 1)
