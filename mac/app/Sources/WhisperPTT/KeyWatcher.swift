import CoreGraphics
import Foundation

/// Hears the trigger keys in every app through a listen-only event tap, which macOS allows
/// once the app has Input Monitoring (or Accessibility). Pressing any other key while a
/// trigger is held reports .otherKey, so Option still types accents and symbols. With
/// several trigger keys, .down comes with the first one pressed and .up when the last one
/// is let go; pressing a second trigger is not "another key".
final class KeyWatcher {
    enum Event { case down, up, otherKey }

    /// Marks the events this app posts itself (its Cmd+V), so they never count as typing.
    static let ownEvents: Int64 = 0x5750_5454
    /// The left/right bits of every modifier in CGEventFlags.
    private static let modifierBits: UInt64 = 0x207F

    var onEvent: (Event) -> Void = { _ in }
    private(set) var isDown = false
    var isRunning: Bool { tap != nil }

    private let keys: [TriggerKey]
    private let triggerFlags: UInt64
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var flags: UInt64 = 0

    init(keys: [TriggerKey]) {
        self.keys = keys
        triggerFlags = keys.reduce(0) { $0 | $1.flag }
    }

    /// False while macOS does not allow it yet; call again once it does.
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        // Mouse clicks too: Cmd-click or Option-click with the trigger held is the key used
        // as a modifier, and used to record silence that Whisper could turn into words.
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue | 1 << CGEventType.keyDown.rawValue
                               | 1 << CGEventType.leftMouseDown.rawValue | 1 << CGEventType.rightMouseDown.rawValue
                               | 1 << CGEventType.otherMouseDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, watcher in
                Unmanaged<KeyWatcher>.fromOpaque(watcher!).takeUnretainedValue().handle(type, event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        isDown = false
    }

    // Not private: Tests/main.swift feeds it synthetic events.
    func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .flagsChanged:
            let now = event.flags.rawValue
            defer { flags = now }
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let ownEvent = keys.contains { $0.keyCode == code }
            // Whether any trigger is held, read from the flags every time rather than
            // counted: a release the tap missed (it is switched off when it falls behind)
            // then cannot leave a key "held" for good. A trigger's own event says it
            // exactly. Another key's event may lack the left/right bits (a key remapper, a
            // remote session), so a held trigger only counts as let go there once its
            // whole family is up as well; otherwise such an event cut dictations short.
            let down = keys.contains {
                now & $0.flag != 0 || (!ownEvent && isDown && now & $0.family != 0)
            }
            if down != isDown {
                isDown = down
                onEvent(down ? .down : .up)
            } else if isDown, !ownEvent, now & ~flags & Self.modifierBits & ~triggerFlags != 0 {
                onEvent(.otherKey)          // another modifier went down
            }
        case .keyDown:
            if isDown, event.getIntegerValueField(.eventSourceUserData) != Self.ownEvents {
                onEvent(.otherKey)
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if isDown { onEvent(.otherKey) }
        default:
            break
        }
    }
}
