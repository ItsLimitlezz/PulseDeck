import Foundation
import CoreAudio
import PulseCore

/// Thin wrappers around the AudioObject property API. Safe to call from any
/// non-real-time thread.
enum CA {
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func fourCC(_ status: OSStatus) -> String {
        let n = UInt32(bitPattern: status)
        let bytes = [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return "'\(String(decoding: bytes, as: UTF8.self))' (\(status))"
        }
        return "\(status)"
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       initial: T) -> T? {
        var addr = address(selector, scope: scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let err = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        return err == noErr ? value : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let err = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        guard err == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func objectList(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                           scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var addr = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: 0, count: count)
        let err = ids.withUnsafeMutableBytes { AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0.baseAddress!) }
        guard err == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    // MARK: Devices

    static func defaultOutputDevice() -> AudioDeviceID? {
        guard let id = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
                           initial: AudioDeviceID(0)), id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func defaultInputDevice() -> AudioDeviceID? {
        guard let id = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice,
                           initial: AudioDeviceID(0)), id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// The Mac's own microphone, if it has one.
    static func builtInMicrophone() -> AudioDeviceID? {
        objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices).first { id in
            get(id, kAudioDevicePropertyTransportType, initial: UInt32(0)) == kAudioDeviceTransportTypeBuiltIn
                && channelCount(id, scope: kAudioObjectPropertyScopeInput) > 0
        }
    }

    static func deviceUID(_ id: AudioDeviceID) -> String? { string(id, kAudioDevicePropertyDeviceUID) }
    static func name(_ id: AudioObjectID) -> String? { string(id, kAudioObjectPropertyName) }

    static func device(forUID uid: String) -> AudioDeviceID? {
        for d in objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
        where deviceUID(d) == uid {
            return d
        }
        return nil
    }

    static func channelCount(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func streamCount(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        objectList(id, kAudioDevicePropertyStreams, scope: scope).count
    }

    static func nominalSampleRate(_ id: AudioDeviceID) -> Double? {
        get(id, kAudioDevicePropertyNominalSampleRate, initial: Float64(0))
    }

    static func inputDevices() -> [AudioDeviceInfo] {
        objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices).compactMap { id in
            let ch = channelCount(id, scope: kAudioObjectPropertyScopeInput)
            guard ch > 0, let uid = deviceUID(id) else { return nil }
            return AudioDeviceInfo(id: uid, name: name(id) ?? uid, inputChannels: ch)
        }
    }

    // MARK: Processes (macOS 14.2+)

    static func processObjects() -> [AudioObjectID] {
        objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
    }

    static func bundleID(ofProcess object: AudioObjectID) -> String? {
        string(object, kAudioProcessPropertyBundleID)
    }

    static func processObject(forPID pid: pid_t) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var qualifier = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                             UInt32(MemoryLayout<pid_t>.size), &qualifier, &size, &object)
        guard err == noErr, object != kAudioObjectUnknown else { return nil }
        return object
    }

    /// Audio process objects whose bundle id starts with `prefix` (helpers included).
    static func processObjects(bundlePrefix prefix: String) -> [AudioObjectID] {
        processObjects().filter { bundleID(ofProcess: $0)?.hasPrefix(prefix) == true }.sorted()
    }
}
