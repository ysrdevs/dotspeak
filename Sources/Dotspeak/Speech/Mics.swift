import AppKit
import AVFoundation
import CoreAudio

/// Whether macOS lets this app use a microphone. In a scratch home macOS is never asked.
enum MicPermission {
    enum State: String {
        case granted, denied
        /// The user has not been asked yet.
        case unknown
    }

    /// Debug: in a scratch home DOTSPEAK_MIC=denied or unknown stands in for macOS's answer.
    nonisolated(unsafe) private static var pretended: State? = App.scratchHome == nil ? nil : State(rawValue: App.environment["DOTSPEAK_MIC"] ?? "granted") ?? .granted
    /// How many times macOS was asked to put its question. For checks.
    nonisolated(unsafe) private(set) static var requests = 0

    static func pretend(_ state: State) {
        guard App.scratchHome != nil else { return }
        pretended = state
    }

    static var state: State {
        if let pretended { return pretended }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        default: return .unknown
        }
    }

    /// Has macOS put its question to the user. `done` hears the answer on the main thread.
    static func request(_ done: @escaping (Bool) -> Void) {
        requests += 1
        if pretended != nil {
            if pretended == .unknown { pretended = .granted }
            let granted = pretended == .granted
            DispatchQueue.main.async { done(granted) }
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async { done(granted) }
        }
    }

    static func openSystemSettings() {
        guard App.scratchHome == nil else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// The microphones the Mac has. Reads only: nothing is listened to here.
enum Mics {
    struct Mic: Equatable {
        var id: AudioDeviceID
        /// The name macOS keeps for the device for good.
        var uid: String
        var name: String
    }

    /// Debug: a scratch home has two made-up microphones.
    static func all() -> [Mic] {
        if App.scratchHome != nil {
            return [Mic(id: 1, uid: "built-in", name: "MacBook Pro Microphone"), Mic(id: 2, uid: "desk", name: "Desk Microphone")]
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard channels(id) > 0, let uid = text(id, kAudioDevicePropertyDeviceUID), let name = text(id, kAudioObjectPropertyName) else { return nil }
            return Mic(id: id, uid: uid, name: name)
        }
    }

    /// The device for a kept name, when it is plugged in.
    static func device(for uid: String?) -> AudioDeviceID? {
        guard let uid else { return nil }
        return all().first { $0.uid == uid }?.id
    }

    /// What the settings show for the kept choice.
    static func title(for uid: String?) -> String {
        guard let uid else { return "Mac's Choice" }
        return all().first { $0.uid == uid }?.name ?? "Not Plugged In"
    }

    private static func channels(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func text(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
