import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Whether macOS lets the app see a held key and type at the cursor. One switch in System Settings covers both.
@MainActor
enum Trust {
    /// Debug: in a scratch home DOTSPEAK_TRUST=granted or denied stands in for macOS's answer, which is never asked.
    private static var pretended: Bool? = App.scratchHome == nil ? nil : (App.environment["DOTSPEAK_TRUST"] ?? "granted") == "granted"

    static func pretend(_ granted: Bool) {
        guard App.scratchHome != nil else { return }
        pretended = granted
    }

    /// Reads where the switch stands. Asks the user nothing.
    static var granted: Bool {
        if let pretended { return pretended }
        return AXIsProcessTrusted()
    }

    /// How many times macOS was asked to show its question in this run. For checks: never without a click.
    private(set) static var requests = 0

    /// Has macOS show its question, which leads to System Settings. Only ever from a click on a button.
    static func ask() {
        requests += 1
        guard App.scratchHome == nil else { return }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openSystemSettings() {
        guard App.scratchHome == nil else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// What the 🌐 key is set to do in System Settings: 0 nothing, 1 change input source, 2 emoji, 3 dictation.
    /// Nil when macOS does not say.
    static var globeKeyUse: Int? {
        if App.scratchHome != nil { return App.environment["DOTSPEAK_GLOBE"].flatMap(Int.init) ?? 0 }
        // System Settings writes it from another app: read it afresh.
        CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
        return CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? Int
    }

    static func openKeyboardSettings() {
        guard App.scratchHome == nil else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Watches the one key that is held to dictate: fn or a right-hand modifier key. macOS only shows keys to an
/// app the user has allowed, so nothing is watched until then, and nothing but that key's ups and downs is
/// ever looked at: no letter that is typed is read or kept.
@MainActor
final class KeyWatcher {
    static let shared = KeyWatcher()

    var onDown: () -> Void = {}
    var onUp: () -> Void = {}
    /// Another key went down while the dictation key was held.
    var onOther: () -> Void = {}

    private var global: Any?
    private var local: Any?
    private var down = false
    private var poll: Timer?
    /// Whether keys are being watched. For checks: never in a scratch home.
    var isWatching: Bool { global != nil }

    /// Starts watching when it is allowed, and looks again every few seconds while it is not: macOS does not
    /// say when the switch is flipped.
    func start() {
        guard App.scratchHome == nil else { return }
        attach()
        guard poll == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.attach() }
        }
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    private func attach() {
        guard global == nil, Trust.granted else { return }
        global = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.see(event) }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.see(event) }
            return event
        }
        NotificationCenter.default.post(name: .trustChanged, object: nil)
    }

    private func see(_ event: NSEvent) {
        let key = Preferences.shared.holdKey
        guard let code = key.keyCode else { return }
        if event.type == .keyDown {
            if down, !event.isARepeat { onOther() }
            return
        }
        feed(keyCode: event.keyCode, flags: event.modifierFlags.rawValue, key: key, code: code)
    }

    /// One change of the modifier keys. Also what a check calls in place of a keyboard.
    func feed(keyCode: UInt16, flags: UInt, key: HoldKey, code: UInt16) {
        guard keyCode == code else {
            // Another modifier key joined in: Shift with fn held is the user doing something else.
            if down, keyCode != code { onOther() }
            return
        }
        let now = flags & key.bit != 0
        guard now != down else { return }
        down = now
        if now { onDown() } else { onUp() }
    }

    /// Forgets a key it thinks is down: after the key itself was changed in the settings.
    func forget() { down = false }
}

extension Notification.Name {
    static let trustChanged = Notification.Name("DotspeakTrustChanged")
    static let shortcutsChanged = Notification.Name("DotspeakShortcutsChanged")
}

/// The shortcut that starts a dictation, and Escape while one is running, through the system's own table of hot
/// keys. That table needs no permission: macOS tells the app only that its own shortcut went down or came up,
/// never what else is typed.
@MainActor
enum Hotkeys {
    enum Standing: Equatable {
        case none
        case on
        /// macOS would not give it: another app has it.
        case taken
    }

    private(set) static var standing = Standing.none
    static var onDown: () -> Void = {}
    static var onUp: () -> Void = {}
    static var onEscape: () -> Void = {}
    /// The keys for putting the last dictation right were pressed.
    static var onFix: () -> Void = {}
    /// How the keys for putting the last dictation right stand.
    private(set) static var fixStanding = Standing.none
    private static var fix: EventHotKeyRef?
    private(set) static var pretendedFix: Shortcut?
    /// The shortcut stays quiet while one is being typed into its settings field.
    static var paused = false

    private static var main: EventHotKeyRef?
    private static var escape: EventHotKeyRef?
    private static var handler: EventHandlerRef?
    private static let signature: OSType = 0x4453_504B // "DSPK"

    /// A scratch home takes no key from the Mac: what would be asked for is only written down.
    private static let pretend = App.scratchHome != nil
    private(set) static var pretended: Shortcut?
    private(set) static var pretendedEscape = false
    /// How many keys macOS is holding for the app. For checks: none in a scratch home.
    static var held: Int { (main == nil ? 0 : 1) + (escape == nil ? 0 : 1) + (fix == nil ? 0 : 1) }

    /// Takes up the shortcut as the settings now have it.
    static func apply() {
        release()
        guard let shortcut = Preferences.shared.shortcut, shortcut.isUsable else {
            standing = .none
            applyFix()
            NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
            return
        }
        applyFix()
        if pretend {
            pretended = shortcut
            standing = .on
        } else {
            installHandler()
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, EventHotKeyID(signature: signature, id: 1), GetEventDispatcherTarget(), 0, &reference)
            main = status == noErr ? reference : nil
            standing = main == nil ? .taken : .on
        }
        NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
    }

    /// Takes up the keys for putting the last dictation right. The same keys as the dictation's are the dictation's.
    private static func applyFix() {
        guard let shortcut = Preferences.shared.fixShortcut, shortcut.isUsable, shortcut != Preferences.shared.shortcut else {
            fixStanding = .none
            return
        }
        if pretend {
            pretendedFix = shortcut
            fixStanding = .on
        } else {
            installHandler()
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, EventHotKeyID(signature: signature, id: 3), GetEventDispatcherTarget(), 0, &reference)
            fix = status == noErr ? reference : nil
            fixStanding = fix == nil ? .taken : .on
        }
    }

    static func release() {
        if let main { UnregisterEventHotKey(main) }
        main = nil
        pretended = nil
        standing = .none
        if let fix { UnregisterEventHotKey(fix) }
        fix = nil
        pretendedFix = nil
        fixStanding = .none
    }

    /// Escape belongs to the app only while it is listening, and to whatever is in front the rest of the time.
    static func holdEscape(_ on: Bool) {
        if pretend {
            pretendedEscape = on
            return
        }
        if on, escape == nil {
            installHandler()
            var reference: EventHotKeyRef?
            if RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: signature, id: 2), GetEventDispatcherTarget(), 0, &reference) == noErr { escape = reference }
        } else if !on, let held = escape {
            UnregisterEventHotKey(held)
            escape = nil
        }
    }

    private static func installHandler() {
        guard handler == nil else { return }
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, let event else { return status }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let which = Int(id.id)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { Hotkeys.fired(which, pressed: pressed) }
            }
            return noErr
        }, 2, &specs, nil, &handler)
    }

    /// A key of the app's went down or came up. Also what a check calls in place of a key.
    static func fired(_ which: Int, pressed: Bool) {
        guard !paused else { return }
        if which == 2 {
            if pressed { onEscape() }
        } else if which == 3 {
            if pressed { onFix() }
        } else if pressed {
            onDown()
        } else {
            onUp()
        }
    }

    static func set(_ shortcut: Shortcut?) {
        Preferences.shared.shortcut = shortcut
        apply()
    }

    static func setFix(_ shortcut: Shortcut?) {
        Preferences.shared.fixShortcut = shortcut
        apply()
    }

    /// The keys for putting the last dictation right, when they are working.
    static var fixShortcut: Shortcut? {
        fixStanding == .on ? Preferences.shared.fixShortcut : nil
    }

    /// The shortcut when it is working.
    static var shortcut: Shortcut? {
        standing == .on ? Preferences.shared.shortcut : nil
    }
}
