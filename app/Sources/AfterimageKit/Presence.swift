import AfterimageEngine
import CoreAudio
import CoreMediaIO
import Foundation
import IOKit.pwr_mgt

/// Is the person here although the keyboard is still? A call, or a video in front, says yes.
// AIDEV-NOTE: only asks the system who is using a microphone or camera; never opens either, so no permission is needed.
public enum Presence {
    /// Listening all the time, so no sign of a call: Siri, dictation, Afterimage itself.
    static let alwaysListening = ["com.apple.corespeechd", "com.apple.assistantd", "com.apple.speechrecognitioncore", "com.apple.siri", "com.apple.voicecontrol", "com.apple.accessibility"]

    /// Bundle ids of the apps recording from a microphone right now.
    public static func micUsers() -> [String] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var list = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &ids) == noErr else { return [] }
        var out: [String] = []
        for id in ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size) {
            var running = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var on: UInt32 = 0, n = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id, &running, 0, nil, &n, &on) == noErr, on != 0 else { continue }
            var bundle = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?
            var m = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let ok = withUnsafeMutablePointer(to: &name) { AudioObjectGetPropertyData(id, &bundle, 0, nil, &m, $0) } == noErr
            let b = ok ? (name?.takeRetainedValue() as String?) ?? "" : ""
            if !out.contains(b) { out.append(b) }
        }
        return out
    }

    /// Some camera is switched on, by whatever app.
    public static func cameraOn() -> Bool {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var list = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &list, 0, nil, &size) == 0, size > 0 else { return false }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        guard CMIOObjectGetPropertyData(system, &list, 0, nil, size, &used, &ids) == 0 else { return false }
        for id in ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size) {
            var running = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var on: UInt32 = 0, n: UInt32 = 0
            if CMIOObjectGetPropertyData(id, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size), &n, &on) == 0, on != 0 { return true }
        }
        return false
    }

    /// The processes keeping the display from sleeping: a video playing, a presentation.
    public static func keepingAwake() -> Set<pid_t> {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let d = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        let display = ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"]
        return Set(d.filter { $0.value.contains { display.contains($0["AssertType"] as? String ?? "") } }.map { pid_t($0.key.int32Value) })
    }

    /// A microphone in use by something that isn't always listening, or a camera: a call.
    public static func inCall(camera: Bool, mic: [String], ignoring: [String]) -> Bool {
        let own = Bundle.main.bundleIdentifier?.lowercased() ?? ""
        let skip = (alwaysListening + ignoring.map { $0.lowercased() }).filter { !$0.isEmpty }
        // A process with no bundle id is a tool, not an app someone is having a call in.
        return camera || mic.map { $0.lowercased() }.contains { b in !b.isEmpty && b != own && !skip.contains { b == $0 || b.hasPrefix($0 + ".") } }
    }

    /// Whether this moment counts as time at the Mac.
    public static func here(idleSeconds: Double, minutes: Int, call: Bool, videoInFront: Bool) -> Bool {
        idleSeconds <= Double(min(max(minutes, 1), 120)) * 60 || call || videoInFront
    }
}

/// What the activity sampler remembers between looks. Used only on the activity queue.
final class ActivityMemory: @unchecked Sendable {
    var checked = Date.distantPast
    var call = false
    var awake: Set<pid_t> = []
    var going = false
    /// The browser reading last made, for which window and when.
    var page: (window: CGWindowID, title: String, at: Date, windows: [BrowserWindow], url: String)?
}
