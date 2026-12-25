import AppKit
import AudioToolbox
import AVFoundation
import Caught
import CoreAudio
import os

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

    /// The same as last heard, for whoever draws: asking can take longer than a frame.
    @MainActor static var known = Answer { state }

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

    /// Whether the microphone a dictation would use is a Bluetooth one: the kept choice, or the Mac's own
    /// when there is none. Such a microphone takes a moment to start, and what is said before it has is not heard.
    static func isWireless(_ uid: String?) -> Bool {
        guard App.scratchHome == nil else { return pretendsWireless }
        var device = device(for: uid) ?? 0
        if device == 0 {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0 else { return false }
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// For checks: a scratch home's microphones are wireless when this says so.
    nonisolated(unsafe) static var pretendsWireless = false

    /// What Settings says under Microphone.
    static func words(wireless: Bool) -> String {
        wireless ? "Bluetooth: wait for the dots to light" : ""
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

/// One microphone being listened to: opened, and closed again. Used from one queue at a time.
final class Microphone {
    enum Opening: Equatable {
        /// Sound comes from it, this many samples a second.
        case opened(rate: Double)
        /// The Mac has no microphone at all.
        case missing
        case refused
    }

    static let noneFound = "No microphone found"
    static let wouldNotStart = "The microphone would not start"

    private static let log = Logger(subsystem: "com.ysr.dotspeak", category: "microphone")
    private var engine = AVAudioEngine()
    private var isOpen = false

    /// Opens the kept microphone, or the Mac's own choice, and hands on each piece of sound as it comes.
    /// A microphone that has just changed how it sends sound, as a Bluetooth one does between dictations, can
    /// refuse to be listened to. Then a new engine, which reads the microphone afresh, is tried once.
    func open(_ uid: String?, heard: @escaping (AVAudioPCMBuffer) -> Void) -> Opening {
        close()
        guard !Mics.all().isEmpty else {
            Self.log.notice("The Mac has no microphone")
            return .missing
        }
        let first = attempt(uid, heard)
        if case .opened = first { return first }
        engine = AVAudioEngine()
        return attempt(uid, heard)
    }

    func close() {
        guard isOpen else { return }
        let engine = engine
        _ = caught {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        isOpen = false
    }

    private func attempt(_ uid: String?, _ heard: @escaping (AVAudioPCMBuffer) -> Void) -> Opening {
        let engine = engine
        var format: AVAudioFormat?
        var failed: Error?
        // AVFAudio raises when it will not have the tap, which would end the app.
        let raised = caught {
            let input = engine.inputNode
            if let device = Mics.device(for: uid), let unit = input.audioUnit {
                var id = device
                AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            }
            let found = input.outputFormat(forBus: 0)
            guard found.sampleRate > 0, found.channelCount > 0 else { return }
            format = found
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 2048, format: found) { buffer, _ in heard(buffer) }
            do {
                engine.prepare()
                try engine.start()
            } catch {
                failed = error
            }
        }
        if raised != nil || failed != nil {
            Self.log.notice("The microphone would not open: \(raised?.reason ?? failed?.localizedDescription ?? "", privacy: .public)")
            _ = caught {
                engine.inputNode.removeTap(onBus: 0)
                engine.stop()
            }
            return .refused
        }
        guard let format else { return .missing }
        isOpen = true
        return .opened(rate: format.sampleRate)
    }
}
