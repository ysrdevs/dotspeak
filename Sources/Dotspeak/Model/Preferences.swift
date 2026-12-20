import AppKit
import NaturalLanguage

/// Where the app keeps what it must remember, and what it is called.
enum App {
    static let name = "Dotspeak"
    static let bundleID = "com.ysr.dotspeak"
    /// Where the app's code and releases are, as owner/name on GitHub.
    static let repository = "ysrdevs/dotspeak"

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static let environment = ProcessInfo.processInfo.environment

    /// Debug: DOTSPEAK_HOME=<folder> keeps a run's settings and history in that folder, away from the real ones,
    /// has a made-up sentence stand in for the microphone, and keeps every window far off screen. Every
    /// automated run sets it.
    static let scratchHome: URL? = environment["DOTSPEAK_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// A folder of the app's own, for files it must keep: the scratch home in a test run.
    static let home: URL = {
        let folder = scratchHome ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
}

/// Settings as keys and values: the user's defaults, or a file in the scratch folder for a test run.
final class SettingsStore {
    private let defaults: UserDefaults?
    private let file: URL?
    private var values: [String: Any] = [:]

    init() {
        if let scratch = App.scratchHome {
            defaults = nil
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            file = scratch.appendingPathComponent("settings.plist")
            if let data = try? Data(contentsOf: file!), let read = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                values = read
            }
        } else {
            defaults = .standard
            file = nil
        }
    }

    func object(_ key: String) -> Any? {
        defaults?.object(forKey: key) ?? values[key]
    }

    func set(_ value: Any?, for key: String) {
        if let defaults {
            defaults.set(value, forKey: key)
            return
        }
        values[key] = value
        if let file, let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0) {
            try? data.write(to: file, options: .atomic)
        }
    }
}

/// The key that is held to dictate, where the Mac lets the app see keys.
enum HoldKey: String, CaseIterable {
    case fn, rightCommand, rightOption, rightControl, none

    var title: String {
        switch self {
        case .fn: return "fn 🌐"
        case .rightCommand: return "Right ⌘"
        case .rightOption: return "Right ⌥"
        case .rightControl: return "Right ⌃"
        case .none: return "None"
        }
    }

    /// The short name for a sentence: "Hold fn and speak".
    var word: String {
        switch self {
        case .fn: return "fn"
        case .rightCommand: return "right ⌘"
        case .rightOption: return "right ⌥"
        case .rightControl: return "right ⌃"
        case .none: return ""
        }
    }

    /// The name in the letters a dot display has.
    var dots: String {
        switch self {
        case .fn: return "FN"
        case .rightCommand: return "RIGHT CMD"
        case .rightOption: return "RIGHT OPT"
        case .rightControl: return "RIGHT CTRL"
        case .none: return ""
        }
    }

    /// The key's number on the keyboard.
    var keyCode: UInt16? {
        switch self {
        case .fn: return 63
        case .rightCommand: return 54
        case .rightOption: return 61
        case .rightControl: return 62
        case .none: return nil
        }
    }

    /// The bit that is set in a key event while this very key is down, and not its twin on the other side.
    var bit: UInt {
        switch self {
        case .fn: return 0x800000
        case .rightCommand: return 0x10
        case .rightOption: return 0x40
        case .rightControl: return 0x2000
        case .none: return 0
        }
    }
}

/// Everything the user can choose. A change is kept at once.
///
/// Debug: DOTSPEAK_SET="key=value,key=value" sets choices for one run without keeping them.
final class Preferences {
    static let shared = Preferences()

    private let store = SettingsStore()
    private var overrides: [String: String] = [:]

    private init() {
        for pair in (App.environment["DOTSPEAK_SET"] ?? "").split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { overrides[parts[0]] = parts[1] }
        }
    }

    private func flag(_ key: String, _ fallback: Bool) -> Bool {
        overrides[key].map { $0 == "true" } ?? (store.object(key) as? Bool ?? fallback)
    }

    var accent: Accent {
        get { Accent(rawValue: overrides["accent"] ?? store.object("accent") as? String ?? "") ?? .amber }
        set { store.set(newValue.rawValue, for: "accent") }
    }

    /// Whether the app asks GitHub once a day which version is the newest.
    var checksForUpdates: Bool {
        get { flag("checksForUpdates", true) }
        set { store.set(newValue, for: "checksForUpdates") }
    }

    /// The key that is held to dictate.
    var holdKey: HoldKey {
        get { HoldKey(rawValue: overrides["holdKey"] ?? store.object("holdKey") as? String ?? "") ?? .fn }
        set { store.set(newValue.rawValue, for: "holdKey") }
    }

    /// A shortcut that does the same. It needs no permission, so it works from the first minute. An empty
    /// entry is "none", so that taking it away is remembered.
    var shortcut: Shortcut? {
        get {
            guard let saved = overrides["shortcut"] ?? store.object("shortcut") as? String else { return Shortcut.standard }
            return Shortcut(saved: saved)
        }
        set { store.set(newValue?.saved ?? "", for: "shortcut") }
    }

    /// The keys that open the last dictation to be put right, or nil for none.
    var fixShortcut: Shortcut? {
        get {
            guard let saved = overrides["fixShortcut"] ?? store.object("fixShortcut") as? String else { return Shortcut.fixing }
            return Shortcut(saved: saved)
        }
        set { store.set(newValue?.saved ?? "", for: "fixShortcut") }
    }

    /// The language that is spoken, as "en-US", nil for the Mac's own, or `anyLanguage` for whatever is spoken.
    var language: String? {
        get { (overrides["language"] ?? store.object("language") as? String).flatMap { $0.isEmpty ? nil : $0 } }
        set { store.set(newValue ?? "", for: "language") }
    }

    /// Kept in place of a language when the model is to tell which one is spoken.
    static let anyLanguage = "auto"

    var tellsLanguage: Bool { language == Self.anyLanguage }

    /// The language the Mac's own recognition listens in. It cannot tell one from another, so whatever is
    /// spoken is heard as the Mac's own language.
    var heardLanguage: String? { tellsLanguage ? nil : language }

    /// The language of a text, as "de", for the rules: the one that was chosen, or the one the text is in.
    func language(of text: String) -> String {
        let own = Locale.current.identifier
        guard tellsLanguage else { return language ?? own }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        // A few words can be read as many languages: unless the text is long enough or the answer is all but
        // certain, the Mac's own language is the likeliest.
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first else { return own }
        return best.value >= 0.99 || (best.value >= 0.85 && text.count >= 16) ? best.key.rawValue : own
    }

    /// What writes the words down. A model that is chosen but not on this Mac leaves the work to the Mac's own.
    var engine: Engine {
        get { Engine(rawValue: overrides["engine"] ?? store.object("engine") as? String ?? "") ?? .mac }
        set { store.set(newValue.rawValue, for: "engine") }
    }

    /// The microphone to listen to, by the name macOS knows it by for good, or nil for the Mac's own choice.
    var microphone: String? {
        get { (store.object("microphone") as? String).flatMap { $0.isEmpty ? nil : $0 } }
        set { store.set(newValue ?? "", for: "microphone") }
    }

    /// Whether what was heard is tidied by the rules. Off types exactly what the Mac heard.
    var cleansUp: Bool {
        get { flag("cleansUp", true) }
        set { store.set(newValue, for: "cleansUp") }
    }

    /// Whether "comma" and "new paragraph" are typed as what they name.
    var obeysCommands: Bool {
        get { flag("obeysCommands", true) }
        set { store.set(newValue, for: "obeysCommands") }
    }

    /// Whether a model goes over the text after the rules have. It does so only once its files are here.
    var polishes: Bool {
        get { flag("polishes", false) }
        set { store.set(newValue, for: "polishes") }
    }

    /// Whether, with text selected, what is said is what to do with it and not something to type.
    var editsBySpeech: Bool {
        get { flag("editsBySpeech", false) }
        set { store.set(newValue, for: "editsBySpeech") }
    }

    /// How the model that tidies is asked to make the text read.
    var tone: Polish.Tone {
        get { Polish.Tone(rawValue: overrides["tone"] ?? store.object("tone") as? String ?? "") ?? .byApp }
        set { store.set(newValue.rawValue, for: "tone") }
    }

    /// Whether a space is put before the text when the cursor sits right after a word.
    var spacesBefore: Bool {
        get { flag("spacesBefore", true) }
        set { store.set(newValue, for: "spacesBefore") }
    }

    /// Whether the small panel sits at the bottom of the screen and not under the menu bar.
    var panelAtBottom: Bool {
        get { flag("panelAtBottom", true) }
        set { store.set(newValue, for: "panelAtBottom") }
    }

    /// Whether the panel shows the words while they are spoken. Without them it is only a pill.
    var showsWords: Bool {
        get { flag("showsWords", false) }
        set { store.set(newValue, for: "showsWords") }
    }

    static let historyChoices = [0, 50, 200, 1000]

    /// How many dictations the history keeps. None keeps nothing at all.
    /// How long the models stay in memory after the last dictation, in seconds. 0 is always, and below 0
    /// is Automatic: for as long as this Mac is in use.
    var restsAfter: Int {
        get { overrides["restsAfter"].flatMap(Int.init) ?? (store.object("restsAfter") as? Int ?? Rest.automatic) }
        set { store.set(newValue, for: "restsAfter") }
    }

    var historyLimit: Int {
        get { overrides["historyLimit"].flatMap(Int.init) ?? (store.object("historyLimit") as? Int ?? 200) }
        set { store.set(newValue, for: "historyLimit") }
    }

    /// The user's own words.
    var terms: [Term] {
        get {
            guard let data = store.object("terms") as? Data else { return [] }
            return (try? JSONDecoder().decode([Term].self, from: data)) ?? []
        }
        set { store.set(try? JSONEncoder().encode(newValue), for: "terms") }
    }

    /// The saved texts.
    var snippets: [Snippet] {
        get {
            guard let data = store.object("snippets") as? Data else { return [] }
            return (try? JSONDecoder().decode([Snippet].self, from: data)) ?? []
        }
        set { store.set(try? JSONEncoder().encode(newValue), for: "snippets") }
    }

    /// Whether other programs on this Mac may ask the app to write recordings down.
    var servesApps: Bool {
        get { flag("servesApps", false) }
        set { store.set(newValue, for: "servesApps") }
    }

    /// The port the local server last had, asked for again so that what was set up to use it goes on working.
    var serverPort: Int {
        get { overrides["serverPort"].flatMap(Int.init) ?? (store.object("serverPort") as? Int ?? LocalServer.usualPort) }
        set { store.set(newValue, for: "serverPort") }
    }

    /// Whether the page that greets a new user, and says what macOS will ask about, has been seen through.
    var welcomed: Bool {
        get { flag("welcomed", false) }
        set { store.set(newValue, for: "welcomed") }
    }

    /// What the rules go by, as the settings now stand.
    var rules: Rules.Options { rules(for: "") }

    /// The same for one text, whose language is found when none was chosen.
    func rules(for text: String) -> Rules.Options {
        Rules.Options(cleanUp: cleansUp, commands: obeysCommands, language: language(of: text), terms: terms, snippets: snippets)
    }

    /// Things the app notes for itself, such as when it last looked for a new version.
    func note(_ key: String) -> Any? { store.object(key) }
    func setNote(_ value: Any?, for key: String) { store.set(value, for: key) }
}
