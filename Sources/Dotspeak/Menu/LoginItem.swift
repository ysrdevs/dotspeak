import AppKit
import ServiceManagement

/// Opening at login, through macOS's own list of login items. The list is only ever changed by a click on
/// the switch; looking at it changes nothing and asks the user nothing.
@MainActor
enum LoginItem {
    enum State: Equatable, Sendable {
        case off
        case on
        /// Asked for, and waiting for the user to allow it in System Settings.
        case needsApproval
    }

    /// How many times the list was asked to change in this run, so a check can tell that opening a window
    /// never does.
    private(set) static var requests = 0

    /// Debug: in a scratch home, DOTSPEAK_LOGIN=on, off or approval shows the switch as it looks in that state, for
    /// a picture. Nothing is asked of macOS for it.
    private static let pretended: State? = {
        guard App.scratchHome != nil else { return nil }
        switch App.environment["DOTSPEAK_LOGIN"] {
        case "on": return .on
        case "off": return .off
        case "approval": return .needsApproval
        default: return nil
        }
    }()

    static let answer = Answer<State>(pretended: pretended) {
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    /// What macOS last said, for whoever draws. Off for the first moment of a run.
    static var state: State { answer.last ?? .off }

    /// Adds the app to the login items or takes it out. Returns what went wrong, in words, or nil.
    @discardableResult
    static func set(_ on: Bool) -> String? {
        requests += 1
        // A test run lives in a scratch folder and must leave the real list alone, whatever it clicks.
        guard App.scratchHome == nil else { return "Not changed in a test run" }
        defer { answer.now() }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func openSystemSettings() {
        guard App.scratchHome == nil else { return }
        SMAppService.openSystemSettingsLoginItems()
    }
}
